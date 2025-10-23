;; Skill-Based Work Matcher Smart Contract
;; Registers workers with skill credentials, posts project requirements, escrows payments,
;; handles disputes, and manages reputation scores

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_WORKER_NOT_FOUND (err u101))
(define-constant ERR_PROJECT_NOT_FOUND (err u102))
(define-constant ERR_INVALID_AMOUNT (err u103))
(define-constant ERR_INSUFFICIENT_FUNDS (err u104))
(define-constant ERR_INVALID_STATUS (err u105))
(define-constant ERR_ALREADY_APPLIED (err u106))
(define-constant ERR_DISPUTE_EXISTS (err u107))
(define-constant ERR_NOT_IN_ESCROW (err u108))

;; Project Status
(define-constant STATUS_OPEN u0)
(define-constant STATUS_IN_PROGRESS u1)
(define-constant STATUS_COMPLETED u2)
(define-constant STATUS_DISPUTED u3)
(define-constant STATUS_CANCELLED u4)

;; Data Variables
(define-data-var worker-nonce uint u0)
(define-data-var project-nonce uint u0)
(define-data-var proposal-nonce uint u0)
(define-data-var platform-fee-rate uint u250) ;; 2.5% in basis points

;; Data Maps
(define-map workers
  { worker-id: uint }
  {
    address: principal,
    name: (string-ascii 50),
    skills: (string-ascii 200),
    hourly-rate: uint,
    total-projects: uint,
    completed-projects: uint,
    reputation-score: uint,
    is-available: bool
  }
)

(define-map worker-address-to-id
  { address: principal }
  { worker-id: uint }
)

(define-map projects
  { project-id: uint }
  {
    client: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    required-skills: (string-ascii 200),
    budget: uint,
    deadline: uint,
    status: uint,
    assigned-worker: (optional uint),
    escrow-amount: uint,
    created-at: uint
  }
)

(define-map proposals
  { proposal-id: uint }
  {
    project-id: uint,
    worker-id: uint,
    proposed-amount: uint,
    proposed-timeline: uint,
    message: (string-ascii 200),
    accepted: bool,
    created-at: uint
  }
)

(define-map escrows
  { project-id: uint }
  {
    amount: uint,
    client: principal,
    worker: principal,
    is-locked: bool,
    milestone-count: uint,
    released-amount: uint
  }
)

(define-map disputes
  { project-id: uint }
  {
    raised-by: principal,
    reason: (string-ascii 300),
    evidence-hash: (buff 32),
    raised-at: uint,
    resolved: bool,
    resolution: (optional (string-ascii 200))
  }
)

(define-map reviews
  { project-id: uint, reviewer: principal }
  {
    rating: uint,
    comment: (string-ascii 200),
    created-at: uint
  }
)

(define-map worker-earnings
  { worker: principal }
  {
    total-earned: uint,
    total-withdrawn: uint,
    pending-amount: uint
  }
)

;; Private Functions

(define-private (calculate-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee-rate)) u10000)
)

(define-private (update-worker-reputation (worker-id uint) (rating uint))
  (let
    (
      (worker (unwrap! (map-get? workers { worker-id: worker-id }) false))
      (current-score (get reputation-score worker))
      (total-projects (get total-projects worker))
      (new-score (if (> total-projects u0)
        (/ (+ (* current-score total-projects) (* rating u20)) (+ total-projects u1))
        (* rating u20)
      ))
    )
    (map-set workers
      { worker-id: worker-id }
      (merge worker { reputation-score: new-score })
    )
    true
  )
)

;; Public Functions

;; Register as a worker
(define-public (register-worker
  (name (string-ascii 50))
  (skills (string-ascii 200))
  (hourly-rate uint)
)
  (let
    (
      (worker-id (+ (var-get worker-nonce) u1))
    )
    (asserts! (is-none (map-get? worker-address-to-id { address: tx-sender })) ERR_UNAUTHORIZED)
    (asserts! (> hourly-rate u0) ERR_INVALID_AMOUNT)
    
    (map-set workers
      { worker-id: worker-id }
      {
        address: tx-sender,
        name: name,
        skills: skills,
        hourly-rate: hourly-rate,
        total-projects: u0,
        completed-projects: u0,
        reputation-score: u100,
        is-available: true
      }
    )
    
    (map-set worker-address-to-id
      { address: tx-sender }
      { worker-id: worker-id }
    )
    
    (var-set worker-nonce worker-id)
    (ok worker-id)
  )
)

;; Post a project
(define-public (post-project
  (title (string-ascii 100))
  (description (string-ascii 500))
  (required-skills (string-ascii 200))
  (budget uint)
  (deadline uint)
)
  (let
    (
      (project-id (+ (var-get project-nonce) u1))
    )
    (asserts! (> budget u0) ERR_INVALID_AMOUNT)
    (asserts! (> deadline stacks-block-height) ERR_INVALID_AMOUNT)
    
    (map-set projects
      { project-id: project-id }
      {
        client: tx-sender,
        title: title,
        description: description,
        required-skills: required-skills,
        budget: budget,
        deadline: deadline,
        status: STATUS_OPEN,
        assigned-worker: none,
        escrow-amount: u0,
        created-at: stacks-block-height
      }
    )
    
    (var-set project-nonce project-id)
    (ok project-id)
  )
)

;; Submit a proposal
(define-public (submit-proposal
  (project-id uint)
  (proposed-amount uint)
  (proposed-timeline uint)
  (message (string-ascii 200))
)
  (let
    (
      (proposal-id (+ (var-get proposal-nonce) u1))
      (project (unwrap! (map-get? projects { project-id: project-id }) ERR_PROJECT_NOT_FOUND))
      (worker-data (unwrap! (map-get? worker-address-to-id { address: tx-sender }) ERR_WORKER_NOT_FOUND))
      (worker-id (get worker-id worker-data))
    )
    (asserts! (is-eq (get status project) STATUS_OPEN) ERR_INVALID_STATUS)
    (asserts! (> proposed-amount u0) ERR_INVALID_AMOUNT)
    
    (map-set proposals
      { proposal-id: proposal-id }
      {
        project-id: project-id,
        worker-id: worker-id,
        proposed-amount: proposed-amount,
        proposed-timeline: proposed-timeline,
        message: message,
        accepted: false,
        created-at: stacks-block-height
      }
    )
    
    (var-set proposal-nonce proposal-id)
    (ok proposal-id)
  )
)

;; Accept proposal and create escrow
(define-public (accept-proposal (proposal-id uint))
  (let
    (
      (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR_PROJECT_NOT_FOUND))
      (project-id (get project-id proposal))
      (project (unwrap! (map-get? projects { project-id: project-id }) ERR_PROJECT_NOT_FOUND))
      (worker-id (get worker-id proposal))
      (worker (unwrap! (map-get? workers { worker-id: worker-id }) ERR_WORKER_NOT_FOUND))
      (escrow-amount (get proposed-amount proposal))
      (platform-fee (calculate-platform-fee escrow-amount))
      (total-required (+ escrow-amount platform-fee))
    )
    (asserts! (is-eq tx-sender (get client project)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status project) STATUS_OPEN) ERR_INVALID_STATUS)
    
    ;; Transfer funds to escrow
    (try! (stx-transfer? total-required tx-sender (as-contract tx-sender)))
    
    ;; Update proposal
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal { accepted: true })
    )
    
    ;; Create escrow
    (map-set escrows
      { project-id: project-id }
      {
        amount: escrow-amount,
        client: tx-sender,
        worker: (get address worker),
        is-locked: true,
        milestone-count: u1,
        released-amount: u0
      }
    )
    
    ;; Update project
    (map-set projects
      { project-id: project-id }
      (merge project {
        status: STATUS_IN_PROGRESS,
        assigned-worker: (some worker-id),
        escrow-amount: escrow-amount
      })
    )
    
    ;; Update worker stats
    (map-set workers
      { worker-id: worker-id }
      (merge worker {
        total-projects: (+ (get total-projects worker) u1),
        is-available: false
      })
    )
    
    (ok true)
  )
)

;; Complete project and release escrow
(define-public (complete-project (project-id uint))
  (let
    (
      (project (unwrap! (map-get? projects { project-id: project-id }) ERR_PROJECT_NOT_FOUND))
      (escrow (unwrap! (map-get? escrows { project-id: project-id }) ERR_NOT_IN_ESCROW))
      (worker-id (unwrap! (get assigned-worker project) ERR_WORKER_NOT_FOUND))
      (worker (unwrap! (map-get? workers { worker-id: worker-id }) ERR_WORKER_NOT_FOUND))
      (platform-fee (calculate-platform-fee (get amount escrow)))
      (worker-payment (- (get amount escrow) platform-fee))
    )
    (asserts! (is-eq tx-sender (get client project)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status project) STATUS_IN_PROGRESS) ERR_INVALID_STATUS)
    
    ;; Release payment to worker
    (try! (as-contract (stx-transfer? worker-payment tx-sender (get worker escrow))))
    
    ;; Transfer platform fee
    (try! (as-contract (stx-transfer? platform-fee tx-sender CONTRACT_OWNER)))
    
    ;; Update project
    (map-set projects
      { project-id: project-id }
      (merge project { status: STATUS_COMPLETED })
    )
    
    ;; Update escrow
    (map-set escrows
      { project-id: project-id }
      (merge escrow {
        is-locked: false,
        released-amount: (get amount escrow)
      })
    )
    
    ;; Update worker
    (map-set workers
      { worker-id: worker-id }
      (merge worker {
        completed-projects: (+ (get completed-projects worker) u1),
        is-available: true
      })
    )
    
    ;; Update worker earnings
    (let
      (
        (earnings (default-to
          { total-earned: u0, total-withdrawn: u0, pending-amount: u0 }
          (map-get? worker-earnings { worker: (get worker escrow) })
        ))
      )
      (map-set worker-earnings
        { worker: (get worker escrow) }
        {
          total-earned: (+ (get total-earned earnings) worker-payment),
          total-withdrawn: (get total-withdrawn earnings),
          pending-amount: (+ (get pending-amount earnings) worker-payment)
        }
      )
    )
    
    (ok true)
  )
)

;; Leave a review
(define-public (leave-review
  (project-id uint)
  (rating uint)
  (comment (string-ascii 200))
)
  (let
    (
      (project (unwrap! (map-get? projects { project-id: project-id }) ERR_PROJECT_NOT_FOUND))
      (worker-id (unwrap! (get assigned-worker project) ERR_WORKER_NOT_FOUND))
    )
    (asserts! (is-eq (get status project) STATUS_COMPLETED) ERR_INVALID_STATUS)
    (asserts! (and (>= rating u1) (<= rating u5)) ERR_INVALID_AMOUNT)
    (asserts! (or
      (is-eq tx-sender (get client project))
      (is-eq (some worker-id) (get assigned-worker project))
    ) ERR_UNAUTHORIZED)
    
    (map-set reviews
      { project-id: project-id, reviewer: tx-sender }
      {
        rating: rating,
        comment: comment,
        created-at: stacks-block-height
      }
    )
    
    ;; Update worker reputation if client reviewing
    (if (is-eq tx-sender (get client project))
      (begin
        (update-worker-reputation worker-id rating)
        (ok true)
      )
      (ok true)
    )
  )
)

;; Raise dispute
(define-public (raise-dispute
  (project-id uint)
  (reason (string-ascii 300))
  (evidence-hash (buff 32))
)
  (let
    (
      (project (unwrap! (map-get? projects { project-id: project-id }) ERR_PROJECT_NOT_FOUND))
      (worker-id (unwrap! (get assigned-worker project) ERR_WORKER_NOT_FOUND))
      (worker (unwrap! (map-get? workers { worker-id: worker-id }) ERR_WORKER_NOT_FOUND))
    )
    (asserts! (is-eq (get status project) STATUS_IN_PROGRESS) ERR_INVALID_STATUS)
    (asserts! (or
      (is-eq tx-sender (get client project))
      (is-eq tx-sender (get address worker))
    ) ERR_UNAUTHORIZED)
    (asserts! (is-none (map-get? disputes { project-id: project-id })) ERR_DISPUTE_EXISTS)
    
    (map-set disputes
      { project-id: project-id }
      {
        raised-by: tx-sender,
        reason: reason,
        evidence-hash: evidence-hash,
        raised-at: stacks-block-height,
        resolved: false,
        resolution: none
      }
    )
    
    (map-set projects
      { project-id: project-id }
      (merge project { status: STATUS_DISPUTED })
    )
    
    (ok true)
  )
)

;; Resolve dispute (admin only)
(define-public (resolve-dispute
  (project-id uint)
  (resolution (string-ascii 200))
  (refund-to-client bool)
)
  (let
    (
      (project (unwrap! (map-get? projects { project-id: project-id }) ERR_PROJECT_NOT_FOUND))
      (dispute (unwrap! (map-get? disputes { project-id: project-id }) ERR_PROJECT_NOT_FOUND))
      (escrow (unwrap! (map-get? escrows { project-id: project-id }) ERR_NOT_IN_ESCROW))
    )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (not (get resolved dispute)) ERR_INVALID_STATUS)
    
    ;; Resolve based on decision
    (if refund-to-client
      (try! (as-contract (stx-transfer? (get amount escrow) tx-sender (get client escrow))))
      (try! (as-contract (stx-transfer? (get amount escrow) tx-sender (get worker escrow))))
    )
    
    (map-set disputes
      { project-id: project-id }
      (merge dispute {
        resolved: true,
        resolution: (some resolution)
      })
    )
    
    (map-set projects
      { project-id: project-id }
      (merge project { status: STATUS_CANCELLED })
    )
    
    (ok true)
  )
)

;; Read-only functions

(define-read-only (get-worker (worker-id uint))
  (map-get? workers { worker-id: worker-id })
)

(define-read-only (get-worker-by-address (address principal))
  (match (map-get? worker-address-to-id { address: address })
    data (map-get? workers { worker-id: (get worker-id data) })
    none
  )
)

(define-read-only (get-project (project-id uint))
  (map-get? projects { project-id: project-id })
)

(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

(define-read-only (get-escrow (project-id uint))
  (map-get? escrows { project-id: project-id })
)

(define-read-only (get-dispute (project-id uint))
  (map-get? disputes { project-id: project-id })
)

(define-read-only (get-review (project-id uint) (reviewer principal))
  (map-get? reviews { project-id: project-id, reviewer: reviewer })
)

(define-read-only (get-worker-earnings (worker principal))
  (map-get? worker-earnings { worker: worker })
)

(define-read-only (get-worker-count)
  (var-get worker-nonce)
)

(define-read-only (get-project-count)
  (var-get project-nonce)
)

(define-read-only (get-platform-fee-rate)
  (var-get platform-fee-rate)
)

;; title: skill-based-work-matcher
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

