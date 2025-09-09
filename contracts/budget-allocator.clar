
;; budget-allocator
;; Government budget allocation and approval system
;; Handles departmental budget planning, approval workflows, and fund distribution

;; constants
(define-constant CONTRACT_ADMIN tx-sender)
(define-constant ERR_UNAUTHORIZED (err u5001))
(define-constant ERR_INVALID_AMOUNT (err u5002))
(define-constant ERR_BUDGET_NOT_FOUND (err u5003))
(define-constant ERR_ALREADY_APPROVED (err u5004))
(define-constant ERR_INSUFFICIENT_FUNDS (err u5005))
(define-constant ERR_INVALID_DEPARTMENT (err u5006))
(define-constant ERR_BUDGET_EXPIRED (err u5007))
(define-constant ERR_APPROVAL_PENDING (err u5008))
(define-constant ERR_INVALID_FISCAL_YEAR (err u5009))

(define-constant MIN_BUDGET_AMOUNT u1000000)      ;; 1 STX minimum
(define-constant MAX_BUDGET_AMOUNT u10000000000)  ;; 10,000 STX maximum
(define-constant FISCAL_YEAR_BLOCKS u52560)       ;; ~1 year in blocks
(define-constant APPROVAL_THRESHOLD u3)           ;; 3 approvals needed

;; budget status constants
(define-constant STATUS_DRAFT u0)
(define-constant STATUS_PENDING_APPROVAL u1)
(define-constant STATUS_APPROVED u2)
(define-constant STATUS_ACTIVE u3)
(define-constant STATUS_EXPIRED u4)
(define-constant STATUS_REJECTED u5)

;; data vars
(define-data-var treasury-balance uint u0)
(define-data-var current-fiscal-year uint u2024)
(define-data-var next-budget-id uint u1)
(define-data-var total-allocated uint u0)
(define-data-var budget-committee-size uint u5)

;; budget proposals
(define-map budget-proposals
  { budget-id: uint }
  {
    department: (string-ascii 32),
    fiscal-year: uint,
    requested-amount: uint,
    approved-amount: uint,
    purpose: (string-ascii 128),
    proposer: principal,
    status: uint,
    creation-block: uint,
    approval-deadline: uint,
    approvals-received: uint,
    rejection-count: uint
  }
)

;; department information
(define-map departments
  { name: (string-ascii 32) }
  {
    head: principal,
    total-allocated: uint,
    current-budget: uint,
    active: bool,
    creation-date: uint,
    last-allocation: uint
  }
)

;; committee members
(define-map committee-members
  { member: principal }
  {
    active: bool,
    approval-count: uint,
    rejection-count: uint,
    joined-block: uint,
    reputation: uint
  }
)

;; budget approvals tracking
(define-map budget-approvals
  { budget-id: uint, approver: principal }
  {
    approved: bool,
    approval-block: uint,
    comments: (string-ascii 64)
  }
)

;; fiscal year summaries
(define-map fiscal-summaries
  { year: uint }
  {
    total-budget: uint,
    total-allocated: uint,
    active-departments: uint,
    proposals-submitted: uint,
    proposals-approved: uint,
    year-start-block: uint
  }
)

;; allocation history
(define-map allocation-history
  { department: (string-ascii 32), year: uint }
  {
    allocations: (list 10 {
      amount: uint,
      date: uint,
      budget-id: uint
    })
  }
)

;; private functions
(define-private (is-committee-member (member principal))
  (default-to false
    (get active (map-get? committee-members { member: member }))
  )
)

(define-private (is-department-active (dept (string-ascii 32)))
  (default-to false
    (get active (map-get? departments { name: dept }))
  )
)

(define-private (update-department-budget (dept (string-ascii 32)) (amount uint))
  (let (
    (dept-info (default-to
      { head: tx-sender, total-allocated: u0, current-budget: u0, active: true, creation-date: block-height, last-allocation: u0 }
      (map-get? departments { name: dept })
    ))
  )
  (map-set departments
    { name: dept }
    (merge dept-info {
      current-budget: (+ (get current-budget dept-info) amount),
      total-allocated: (+ (get total-allocated dept-info) amount),
      last-allocation: block-height
    })
  )
  true
  )
)

(define-private (record-allocation (dept (string-ascii 32)) (amount uint) (budget-id uint))
  (let (
    (year (var-get current-fiscal-year))
    (history (default-to { allocations: (list) }
      (map-get? allocation-history { department: dept, year: year })
    ))
    (current-allocations (get allocations history))
    (new-allocation { amount: amount, date: block-height, budget-id: budget-id })
  )
  (map-set allocation-history
    { department: dept, year: year }
    { allocations: (unwrap-panic (as-max-len? (append current-allocations new-allocation) u10)) }
  )
  true
  )
)

;; public functions
(define-public (add-committee-member (member principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_ADMIN) ERR_UNAUTHORIZED)
    (map-set committee-members
      { member: member }
      { active: true, approval-count: u0, rejection-count: u0, joined-block: block-height, reputation: u100 }
    )
    (var-set budget-committee-size (+ (var-get budget-committee-size) u1))
    (ok true)
  )
)

(define-public (register-department (name (string-ascii 32)) (head principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_ADMIN) ERR_UNAUTHORIZED)
    (asserts! (> (len name) u0) ERR_INVALID_DEPARTMENT)
    (map-set departments
      { name: name }
      { head: head, total-allocated: u0, current-budget: u0, active: true, creation-date: block-height, last-allocation: u0 }
    )
    (ok true)
  )
)

(define-public (submit-budget-proposal (department (string-ascii 32)) (amount uint) (purpose (string-ascii 128)))
  (let (
    (budget-id (var-get next-budget-id))
    (dept-info (map-get? departments { name: department }))
    (deadline (+ block-height u1440)) ;; ~10 days approval deadline
  )
  (asserts! (is-some dept-info) ERR_INVALID_DEPARTMENT)
  (asserts! (is-department-active department) ERR_INVALID_DEPARTMENT)
  (asserts! (>= amount MIN_BUDGET_AMOUNT) ERR_INVALID_AMOUNT)
  (asserts! (<= amount MAX_BUDGET_AMOUNT) ERR_INVALID_AMOUNT)
  
  (map-set budget-proposals
    { budget-id: budget-id }
    {
      department: department,
      fiscal-year: (var-get current-fiscal-year),
      requested-amount: amount,
      approved-amount: u0,
      purpose: purpose,
      proposer: tx-sender,
      status: STATUS_PENDING_APPROVAL,
      creation-block: block-height,
      approval-deadline: deadline,
      approvals-received: u0,
      rejection-count: u0
    }
  )
  
  (var-set next-budget-id (+ budget-id u1))
  (ok budget-id)
  )
)

(define-public (approve-budget (budget-id uint) (comments (string-ascii 64)))
  (let (
    (proposal (unwrap! (map-get? budget-proposals { budget-id: budget-id }) ERR_BUDGET_NOT_FOUND))
    (approver tx-sender)
    (existing-approval (map-get? budget-approvals { budget-id: budget-id, approver: approver }))
  )
  (asserts! (is-committee-member approver) ERR_UNAUTHORIZED)
  (asserts! (is-eq (get status proposal) STATUS_PENDING_APPROVAL) ERR_ALREADY_APPROVED)
  (asserts! (<= block-height (get approval-deadline proposal)) ERR_BUDGET_EXPIRED)
  (asserts! (is-none existing-approval) ERR_ALREADY_APPROVED)
  
  (map-set budget-approvals
    { budget-id: budget-id, approver: approver }
    { approved: true, approval-block: block-height, comments: comments }
  )
  
  (let (
    (new-approval-count (+ (get approvals-received proposal) u1))
    (updated-proposal (merge proposal { approvals-received: new-approval-count }))
  )
  (map-set budget-proposals
    { budget-id: budget-id }
    (if (>= new-approval-count APPROVAL_THRESHOLD)
      (merge updated-proposal { status: STATUS_APPROVED, approved-amount: (get requested-amount proposal) })
      updated-proposal
    )
  )
  
  ;; Update committee member stats
  (let (
    (member-info (unwrap-panic (map-get? committee-members { member: approver })))
  )
  (map-set committee-members
    { member: approver }
    (merge member-info { approval-count: (+ (get approval-count member-info) u1) })
  )
  )
  
  (ok new-approval-count)
  )
  )
)

(define-public (allocate-approved-budget (budget-id uint))
  (let (
    (proposal (unwrap! (map-get? budget-proposals { budget-id: budget-id }) ERR_BUDGET_NOT_FOUND))
    (department (get department proposal))
    (amount (get approved-amount proposal))
  )
  (asserts! (is-eq tx-sender CONTRACT_ADMIN) ERR_UNAUTHORIZED)
  (asserts! (is-eq (get status proposal) STATUS_APPROVED) ERR_APPROVAL_PENDING)
  (asserts! (>= (var-get treasury-balance) amount) ERR_INSUFFICIENT_FUNDS)
  
  (map-set budget-proposals
    { budget-id: budget-id }
    (merge proposal { status: STATUS_ACTIVE })
  )
  
  (update-department-budget department amount)
  (record-allocation department amount budget-id)
  (var-set treasury-balance (- (var-get treasury-balance) amount))
  (var-set total-allocated (+ (var-get total-allocated) amount))
  
  (ok true)
  )
)

(define-public (fund-treasury (amount uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_ADMIN) ERR_UNAUTHORIZED)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set treasury-balance (+ (var-get treasury-balance) amount))
    (ok true)
  )
)

(define-public (set-fiscal-year (year uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_ADMIN) ERR_UNAUTHORIZED)
    (asserts! (> year (var-get current-fiscal-year)) ERR_INVALID_FISCAL_YEAR)
    
    ;; Update fiscal year summary
    (let (
      (current-year (var-get current-fiscal-year))
      (summary (default-to
        { total-budget: u0, total-allocated: u0, active-departments: u0, proposals-submitted: u0, proposals-approved: u0, year-start-block: u0 }
        (map-get? fiscal-summaries { year: current-year })
      ))
    )
    (map-set fiscal-summaries
      { year: current-year }
      (merge summary { total-allocated: (var-get total-allocated) })
    )
    )
    
    (var-set current-fiscal-year year)
    (var-set total-allocated u0)
    (ok true)
  )
)

;; read-only functions
(define-read-only (get-budget-proposal (budget-id uint))
  (map-get? budget-proposals { budget-id: budget-id })
)

(define-read-only (get-department-info (name (string-ascii 32)))
  (map-get? departments { name: name })
)

(define-read-only (get-committee-member (member principal))
  (map-get? committee-members { member: member })
)

(define-read-only (get-allocation-history (department (string-ascii 32)) (year uint))
  (map-get? allocation-history { department: department, year: year })
)

(define-read-only (get-fiscal-summary (year uint))
  (map-get? fiscal-summaries { year: year })
)

(define-read-only (get-treasury-stats)
  {
    treasury-balance: (var-get treasury-balance),
    current-fiscal-year: (var-get current-fiscal-year),
    total-allocated: (var-get total-allocated),
    committee-size: (var-get budget-committee-size),
    next-budget-id: (var-get next-budget-id)
  }
)

(define-read-only (get-budget-approval (budget-id uint) (approver principal))
  (map-get? budget-approvals { budget-id: budget-id, approver: approver })
)

