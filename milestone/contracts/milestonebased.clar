;; Milestone-Based Delivery System with Progress Tracking
;; Enables phased payments based on milestone completion

(define-constant SYSTEM_ADMIN tx-sender)
(define-constant ERR_ADMIN_ONLY (err u400))
(define-constant ERR_UNAUTHORIZED_ACCESS (err u401))
(define-constant ERR_PROJECT_NOT_FOUND (err u402))
(define-constant ERR_INSUFFICIENT_BALANCE (err u403))
(define-constant ERR_INVALID_AMOUNT (err u404))
(define-constant ERR_PROJECT_ACTIVE (err u405))
(define-constant ERR_PROJECT_INACTIVE (err u406))
(define-constant ERR_MILESTONE_NOT_FOUND (err u407))
(define-constant ERR_MILESTONE_COMPLETED (err u408))
(define-constant ERR_MILESTONE_PENDING (err u409))
(define-constant ERR_INVALID_MILESTONE_DATA (err u410))
(define-constant ERR_DISPUTE_ACTIVE (err u411))
(define-constant ERR_NO_DISPUTE (err u412))
(define-constant ERR_SYSTEM_SUSPENDED (err u413))
(define-constant ERR_INVALID_DESCRIPTION (err u414))

;; Project states
(define-constant PROJECT_CREATED u1)
(define-constant PROJECT_ACTIVE u2)
(define-constant PROJECT_COMPLETED u3)
(define-constant PROJECT_CANCELLED u4)
(define-constant PROJECT_DISPUTED u5)

;; Milestone states
(define-constant MILESTONE_PENDING u1)
(define-constant MILESTONE_IN_PROGRESS u2)
(define-constant MILESTONE_SUBMITTED u3)
(define-constant MILESTONE_APPROVED u4)
(define-constant MILESTONE_REJECTED u5)

;; Configuration
(define-constant MAX_MILESTONES u10)
(define-constant MAX_PROJECT_DURATION u52560)
(define-constant MIN_PROJECT_DURATION u144)
(define-constant SYSTEM_FEE_BPS u75)
(define-constant REVIEW_PERIOD u1008)
(define-constant DESC_MAX_LEN u300)

;; System state
(define-data-var system-suspended bool false)
(define-data-var next-project-id uint u1)
(define-data-var total-projects uint u0)
(define-data-var total-project-value uint u0)
(define-data-var system-fees-collected uint u0)
(define-data-var fee-rate uint SYSTEM_FEE_BPS)

;; Project structure
(define-map projects
  uint
  {
    client: principal,
    contractor: principal,
    total-amount: uint,
    system-fee: uint,
    project-description: (string-ascii 300),
    state: uint,
    created-block: uint,
    deadline-block: uint,
    completed-block: (optional uint),
    milestone-count: uint,
    completed-milestones: uint,
    dispute-initiated-block: (optional uint),
    dispute-deadline: (optional uint)
  }
)

;; Milestone structure
(define-map milestones
  {project-id: uint, milestone-index: uint}
  {
    description: (string-ascii 300),
    payment-amount: uint,
    state: uint,
    created-block: uint,
    submitted-block: (optional uint),
    approved-block: (optional uint),
    rejected-block: (optional uint),
    submission-evidence: (optional (string-ascii 500))
  }
)

;; Dispute tracking
(define-map project-disputes
  uint
  {
    initiated-by: principal,
    dispute-reason: (string-ascii 300),
    client-evidence: (optional (string-ascii 500)),
    contractor-evidence: (optional (string-ascii 500)),
    resolution: (optional uint),
    resolved-block: (optional uint)
  }
)

;; User project statistics
(define-map user-project-stats
  principal
  {
    projects-count: uint,
    completed-count: uint,
    total-value: uint,
    disputes-count: uint
  }
)

;; Security: Check if system is suspended
(define-private (is-system-suspended)
  (var-get system-suspended)
)

;; Security: Verify admin
(define-private (is-admin)
  (is-eq tx-sender SYSTEM_ADMIN)
)

;; Optimization: Calculate system fee
(define-private (calculate-system-fee (amount uint))
  (/ (* amount (var-get fee-rate)) u10000)
)

;; Enhanced validation: Project parameters
(define-private (validate-project-params
  (total-amount uint)
  (deadline-block uint)
  (description (string-ascii 300))
  (milestone-count uint)
)
  (and
    (> total-amount u0)
    (<= total-amount u1000000000000)
    (> deadline-block stacks-block-height)
    (<= (- deadline-block stacks-block-height) MAX_PROJECT_DURATION)
    (>= (- deadline-block stacks-block-height) MIN_PROJECT_DURATION)
    (>= (len description) u5)
    (<= (len description) DESC_MAX_LEN)
    (> milestone-count u0)
    (<= milestone-count MAX_MILESTONES)
  )
)

;; Enhanced validation: Milestone description
(define-private (validate-milestone-description (desc (string-ascii 300)))
  (and
    (>= (len desc) u5)
    (<= (len desc) DESC_MAX_LEN)
  )
)

;; Public: Create project
(define-public (create-project
  (contractor principal)
  (total-amount uint)
  (deadline-block uint)
  (description (string-ascii 300))
  (milestone-count uint)
)
  (let (
    (project-id (var-get next-project-id))
    (system-fee (calculate-system-fee total-amount))
  )
    (begin
      (asserts! (not (is-system-suspended)) ERR_SYSTEM_SUSPENDED)
      (asserts! (validate-project-params total-amount deadline-block description milestone-count) ERR_INVALID_AMOUNT)
      (asserts! (not (is-eq tx-sender contractor)) ERR_UNAUTHORIZED_ACCESS)
      
      (map-set projects project-id {
        client: tx-sender,
        contractor: contractor,
        total-amount: total-amount,
        system-fee: system-fee,
        project-description: description,
        state: PROJECT_CREATED,
        created-block: stacks-block-height,
        deadline-block: deadline-block,
        completed-block: none,
        milestone-count: milestone-count,
        completed-milestones: u0,
        dispute-initiated-block: none,
        dispute-deadline: none
      })
      
      (var-set next-project-id (+ project-id u1))
      (var-set total-projects (+ (var-get total-projects) u1))
      
      (print {
        action: "create-project",
        project-id: project-id,
        client: tx-sender,
        contractor: contractor,
        total-amount: total-amount
      })
      
      (ok project-id)
    )
  )
)

;; Public: Add milestone
(define-public (add-milestone
  (project-id uint)
  (milestone-index uint)
  (description (string-ascii 300))
  (payment-amount uint)
)
  (let (
    (project (unwrap! (map-get? projects project-id) ERR_PROJECT_NOT_FOUND))
  )
    (begin
      (asserts! (not (is-system-suspended)) ERR_SYSTEM_SUSPENDED)
      (asserts! (is-eq tx-sender (get client project)) ERR_UNAUTHORIZED_ACCESS)
      (asserts! (is-eq (get state project) PROJECT_CREATED) ERR_PROJECT_ACTIVE)
      (asserts! (validate-milestone-description description) ERR_INVALID_DESCRIPTION)
      (asserts! (> payment-amount u0) ERR_INVALID_AMOUNT)
      (asserts! (< milestone-index (get milestone-count project)) ERR_INVALID_MILESTONE_DATA)
      
      (map-set milestones {project-id: project-id, milestone-index: milestone-index} {
        description: description,
        payment-amount: payment-amount,
        state: MILESTONE_PENDING,
        created-block: stacks-block-height,
        submitted-block: none,
        approved-block: none,
        rejected-block: none,
        submission-evidence: none
      })
      
      (print {
        action: "add-milestone",
        project-id: project-id,
        milestone-index: milestone-index,
        payment-amount: payment-amount
      })
      
      (ok true)
    )
  )
)

;; Public: Fund project
(define-public (fund-project (project-id uint))
  (let (
    (project (unwrap! (map-get? projects project-id) ERR_PROJECT_NOT_FOUND))
  )
    (begin
      (asserts! (not (is-system-suspended)) ERR_SYSTEM_SUSPENDED)
      (asserts! (is-eq tx-sender (get client project)) ERR_UNAUTHORIZED_ACCESS)
      (asserts! (is-eq (get state project) PROJECT_CREATED) ERR_PROJECT_ACTIVE)
      
      (let (
        (total-amount (+ (get total-amount project) (get system-fee project)))
      )
        (try! (stx-transfer? total-amount tx-sender (as-contract tx-sender)))
        
        (map-set projects project-id 
          (merge project {state: PROJECT_ACTIVE}))
        
        (var-set total-project-value (+ (var-get total-project-value) (get total-amount project)))
        
        (print {
          action: "fund-project",
          project-id: project-id,
          amount: (get total-amount project)
        })
        
        (ok true)
      )
    )
  )
)

;; Public: Submit milestone
(define-public (submit-milestone
  (project-id uint)
  (milestone-index uint)
  (evidence (string-ascii 500))
)
  (let (
    (project (unwrap! (map-get? projects project-id) ERR_PROJECT_NOT_FOUND))
    (milestone (unwrap! (map-get? milestones {project-id: project-id, milestone-index: milestone-index}) ERR_MILESTONE_NOT_FOUND))
  )
    (begin
      (asserts! (not (is-system-suspended)) ERR_SYSTEM_SUSPENDED)
      (asserts! (is-eq tx-sender (get contractor project)) ERR_UNAUTHORIZED_ACCESS)
      (asserts! (is-eq (get state project) PROJECT_ACTIVE) ERR_PROJECT_INACTIVE)
      (asserts! (is-eq (get state milestone) MILESTONE_PENDING) ERR_MILESTONE_PENDING)
      
      (map-set milestones {project-id: project-id, milestone-index: milestone-index}
        (merge milestone {
          state: MILESTONE_SUBMITTED,
          submitted-block: (some stacks-block-height),
          submission-evidence: (some evidence)
        }))
      
      (print {
        action: "submit-milestone",
        project-id: project-id,
        milestone-index: milestone-index
      })
      
      (ok true)
    )
  )
)

;; Public: Approve milestone
(define-public (approve-milestone (project-id uint) (milestone-index uint))
  (let (
    (project (unwrap! (map-get? projects project-id) ERR_PROJECT_NOT_FOUND))
    (milestone (unwrap! (map-get? milestones {project-id: project-id, milestone-index: milestone-index}) ERR_MILESTONE_NOT_FOUND))
  )
    (begin
      (asserts! (not (is-system-suspended)) ERR_SYSTEM_SUSPENDED)
      (asserts! (is-eq tx-sender (get client project)) ERR_UNAUTHORIZED_ACCESS)
      (asserts! (is-eq (get state project) PROJECT_ACTIVE) ERR_PROJECT_INACTIVE)
      (asserts! (is-eq (get state milestone) MILESTONE_SUBMITTED) ERR_MILESTONE_COMPLETED)
      
      (try! (as-contract (stx-transfer? (get payment-amount milestone) tx-sender (get contractor project))))
      
      (map-set milestones {project-id: project-id, milestone-index: milestone-index}
        (merge milestone {
          state: MILESTONE_APPROVED,
          approved-block: (some stacks-block-height)
        }))
      
      (map-set projects project-id 
        (merge project {
          completed-milestones: (+ (get completed-milestones project) u1)
        }))
      
      (print {
        action: "approve-milestone",
        project-id: project-id,
        milestone-index: milestone-index
      })
      
      (ok true)
    )
  )
)

;; Public: Initiate dispute
(define-public (initiate-project-dispute (project-id uint) (reason (string-ascii 300)))
  (let (
    (project (unwrap! (map-get? projects project-id) ERR_PROJECT_NOT_FOUND))
  )
    (begin
      (asserts! (not (is-system-suspended)) ERR_SYSTEM_SUSPENDED)
      (asserts! (is-eq (get state project) PROJECT_ACTIVE) ERR_PROJECT_INACTIVE)
      (asserts! (is-none (get dispute-initiated-block project)) ERR_DISPUTE_ACTIVE)
      
      (map-set project-disputes project-id {
        initiated-by: tx-sender,
        dispute-reason: reason,
        client-evidence: none,
        contractor-evidence: none,
        resolution: none,
        resolved-block: none
      })
      
      (map-set projects project-id 
        (merge project {
          state: PROJECT_DISPUTED,
          dispute-initiated-block: (some stacks-block-height),
          dispute-deadline: (some (+ stacks-block-height REVIEW_PERIOD))
        }))
      
      (print {action: "initiate-project-dispute", project-id: project-id})
      (ok true)
    )
  )
)

;; Admin: Suspend system
(define-public (suspend-system)
  (begin
    (asserts! (is-admin) ERR_ADMIN_ONLY)
    (var-set system-suspended true)
    (print {action: "suspend-system"})
    (ok true)
  )
)

;; Admin: Resume system
(define-public (resume-system)
  (begin
    (asserts! (is-admin) ERR_ADMIN_ONLY)
    (var-set system-suspended false)
    (print {action: "resume-system"})
    (ok true)
  )
)

;; Read-only: Get project
(define-read-only (get-project (project-id uint))
  (map-get? projects project-id)
)

;; Read-only: Get milestone
(define-read-only (get-milestone (project-id uint) (milestone-index uint))
  (map-get? milestones {project-id: project-id, milestone-index: milestone-index})
)

;; Read-only: Get dispute
(define-read-only (get-project-dispute (project-id uint))
  (map-get? project-disputes project-id)
)

;; Read-only: Get system stats
(define-read-only (get-system-stats)
  {
    total-projects: (var-get total-projects),
    total-project-value: (var-get total-project-value),
    system-fees: (var-get system-fees-collected),
    is-suspended: (is-system-suspended)
  }
)
