
;; expense-tracker
;; Tracks government department expenses with validation, approvals, and audits
;; No cross-contract calls. Standalone logic.

;; constants
(define-constant ERR_UNAUTHORIZED (err u6001))
(define-constant ERR_INVALID_AMOUNT (err u6002))
(define-constant ERR_DEPARTMENT_NOT_FOUND (err u6003))
(define-constant ERR_EXPENSE_NOT_FOUND (err u6004))
(define-constant ERR_ALREADY_APPROVED (err u6005))
(define-constant ERR_NOT_PENDING (err u6006))
(define-constant ERR_INVALID_CATEGORY (err u6007))
(define-constant ERR_BUDGET_EXCEEDED (err u6008))
(define-constant ERR_INVALID_PERIOD (err u6009))

(define-constant STATUS_PENDING u0)
(define-constant STATUS_APPROVED u1)
(define-constant STATUS_REJECTED u2)
(define-constant STATUS_PAID u3)

(define-constant CATEGORY_MAX u10)
(define-constant MIN_EXPENSE u1)
(define-constant MAX_EXPENSE u1000000000)

;; data vars
(define-data-var controller principal tx-sender)
(define-data-var next-expense-id uint u1)
(define-data-var total-expense-amount uint u0)

;; departments registry (local to this contract)
(define-map departments
  { name: (string-ascii 32) }
  {
    owner: principal,
    monthly-budget: uint,
    spent-this-month: uint,
    active: bool,
    updated-block: uint
  }
)

;; expenses
(define-map expenses
  { id: uint }
  {
    department: (string-ascii 32),
    amount: uint,
    category: uint,
    description: (string-ascii 128),
    status: uint,
    created-by: principal,
    created-block: uint,
    approved-by: (optional principal),
    approved-block: (optional uint),
    paid-block: (optional uint)
  }
)

;; approvals registry per expense
(define-map approvals
  { id: uint }
  {
    approvers: (list 10 principal),
    rejections: (list 10 principal)
  }
)

;; category registry
(define-map categories
  { id: uint }
  { active: bool, name: (string-ascii 32) }
)

;; audit log (per department, last 20 entries)
(define-map audit-log
  { department: (string-ascii 32) }
  {
    entries: (list 20 {
      id: uint,
      action: (string-ascii 16),
      amount: uint,
      block: uint
    })
  }
)

;; helpers
(define-private (is-controller (who principal))
  (is-eq who (var-get controller))
)

(define-private (append-audit (dept (string-ascii 32)) (id uint) (action (string-ascii 16)) (amount uint))
  (let (
    (log (default-to { entries: (list) } (map-get? audit-log { department: dept })))
    (entries (get entries log))
  )
  (begin
    (map-set audit-log { department: dept }
      { entries: (unwrap-panic (as-max-len? (append entries { id: id, action: action, amount: amount, block: block-height }) u20)) }
    )
    true
  )
  )
)

(define-private (inc-this-month (dept (string-ascii 32)) (amount uint))
  (let ((d (unwrap-panic (map-get? departments { name: dept }))))
    (begin
      (map-set departments { name: dept }
        (merge d { spent-this-month: (+ (get spent-this-month d) amount), updated-block: block-height })
      )
      true
    )
  )
)

(define-private (within-budget (dept (string-ascii 32)) (amount uint))
  (let ((d (unwrap-panic (map-get? departments { name: dept }))))
    (<= (+ (get spent-this-month d) amount) (get monthly-budget d))
  )
)

;; public API
(define-public (register-department (name (string-ascii 32)) (owner principal) (monthly-budget uint))
  (begin
    (asserts! (is-controller tx-sender) ERR_UNAUTHORIZED)
    (asserts! (> (len name) u0) ERR_DEPARTMENT_NOT_FOUND)
    (map-set departments { name: name } { owner: owner, monthly-budget: monthly-budget, spent-this-month: u0, active: true, updated-block: block-height })
    (ok true)
  )
)

(define-public (set-category (id uint) (label (string-ascii 32)) (active bool))
  (begin
    (asserts! (is-controller tx-sender) ERR_UNAUTHORIZED)
    (asserts! (> id u0) ERR_INVALID_CATEGORY)
    (map-set categories { id: id } { active: active, name: label })
    (ok true)
  )
)

(define-public (submit-expense (department (string-ascii 32)) (amount uint) (category uint) (description (string-ascii 128)))
  (let ((dept (map-get? departments { name: department }))
        (cat (map-get? categories { id: category }))
        (id (var-get next-expense-id)))
    (asserts! (is-some dept) ERR_DEPARTMENT_NOT_FOUND)
    (asserts! (is-some cat) ERR_INVALID_CATEGORY)
    (asserts! (get active (unwrap-panic cat)) ERR_INVALID_CATEGORY)
    (asserts! (and (>= amount MIN_EXPENSE) (<= amount MAX_EXPENSE)) ERR_INVALID_AMOUNT)
    (asserts! (within-budget department amount) ERR_BUDGET_EXCEEDED)

    (map-set expenses { id: id }
      { department: department, amount: amount, category: category, description: description, status: STATUS_PENDING, created-by: tx-sender, created-block: block-height, approved-by: none, approved-block: none, paid-block: none }
    )
    (map-set approvals { id: id } { approvers: (list), rejections: (list) })
    (append-audit department id "submit" amount)
    (var-set next-expense-id (+ id u1))
    (ok id)
  )
)

(define-public (approve-expense (id uint))
  (let ((exp (unwrap! (map-get? expenses { id: id }) ERR_EXPENSE_NOT_FOUND))
        (dept (unwrap! (map-get? departments { name: (get department exp) }) ERR_DEPARTMENT_NOT_FOUND))
        (ap (unwrap-panic (map-get? approvals { id: id }))))
    (asserts! (or (is-controller tx-sender) (is-eq tx-sender (get owner dept))) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status exp) STATUS_PENDING) ERR_NOT_PENDING)
    (asserts! (within-budget (get department exp) (get amount exp)) ERR_BUDGET_EXCEEDED)

    (map-set expenses { id: id }
      (merge exp { status: STATUS_APPROVED, approved-by: (some tx-sender), approved-block: (some block-height) })
    )
    (map-set approvals { id: id } { approvers: (unwrap-panic (as-max-len? (append (get approvers ap) tx-sender) u10)), rejections: (get rejections ap) })
    (append-audit (get department exp) id "approve" (get amount exp))
    (ok true)
  )
)

(define-public (reject-expense (id uint))
  (let ((exp (unwrap! (map-get? expenses { id: id }) ERR_EXPENSE_NOT_FOUND))
        (dept (unwrap! (map-get? departments { name: (get department exp) }) ERR_DEPARTMENT_NOT_FOUND))
        (ap (unwrap-panic (map-get? approvals { id: id }))))
    (asserts! (or (is-controller tx-sender) (is-eq tx-sender (get owner dept))) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status exp) STATUS_PENDING) ERR_NOT_PENDING)

    (map-set expenses { id: id } (merge exp { status: STATUS_REJECTED }))
    (map-set approvals { id: id } { approvers: (get approvers ap), rejections: (unwrap-panic (as-max-len? (append (get rejections ap) tx-sender) u10)) })
    (append-audit (get department exp) id "reject" (get amount exp))
    (ok true)
  )
)

(define-public (mark-paid (id uint))
  (let ((exp (unwrap! (map-get? expenses { id: id }) ERR_EXPENSE_NOT_FOUND)))
    (asserts! (or (is-controller tx-sender) (is-eq tx-sender (get created-by exp))) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status exp) STATUS_APPROVED) ERR_ALREADY_APPROVED)
    (map-set expenses { id: id } (merge exp { status: STATUS_PAID, paid-block: (some block-height) }))
    (inc-this-month (get department exp) (get amount exp))
    (append-audit (get department exp) id "paid" (get amount exp))
    (var-set total-expense-amount (+ (var-get total-expense-amount) (get amount exp)))
    (ok true)
  )
)

(define-public (set-monthly-budget (department (string-ascii 32)) (new-budget uint))
  (begin
    (asserts! (is-controller tx-sender) ERR_UNAUTHORIZED)
    (let ((d (unwrap! (map-get? departments { name: department }) ERR_DEPARTMENT_NOT_FOUND)))
      (map-set departments { name: department } (merge d { monthly-budget: new-budget, updated-block: block-height }))
    )
    (ok true)
  )
)

(define-public (reset-month (department (string-ascii 32)))
  (begin
    (asserts! (is-controller tx-sender) ERR_UNAUTHORIZED)
    (let ((d (unwrap! (map-get? departments { name: department }) ERR_DEPARTMENT_NOT_FOUND)))
      (map-set departments { name: department } (merge d { spent-this-month: u0, updated-block: block-height }))
    )
    (ok true)
  )
)

;; read-only
(define-read-only (get-department (name (string-ascii 32)))
  (map-get? departments { name: name })
)

(define-read-only (get-expense (id uint))
  (map-get? expenses { id: id })
)

(define-read-only (get-approvals (id uint))
  (map-get? approvals { id: id })
)

(define-read-only (get-category (id uint))
  (map-get? categories { id: id })
)

(define-read-only (get-audit (department (string-ascii 32)))
  (map-get? audit-log { department: department })
)

(define-read-only (stats)
  {
    controller: (var-get controller),
    next-expense-id: (var-get next-expense-id),
    total-expense-amount: (var-get total-expense-amount)
  }
)

