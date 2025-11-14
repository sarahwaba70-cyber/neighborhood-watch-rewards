;; Neighborhood Watch Rewards Smart Contract
;; A decentralized community safety incentive system that rewards verified incident reporting

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-zone-inactive (err u105))
(define-constant err-already-validated (err u106))
(define-constant err-invalid-amount (err u107))
(define-constant err-insufficient-pool (err u108))
(define-constant err-report-not-pending (err u109))
(define-constant err-cannot-self-validate (err u110))

;; Report status constants
(define-constant status-pending u0)
(define-constant status-approved u1)
(define-constant status-rejected u2)

;; Report category constants
(define-constant category-suspicious-activity u1)
(define-constant category-vandalism u2)
(define-constant category-maintenance u3)
(define-constant category-safety-hazard u4)
(define-constant category-other u5)

;; Data Variables
(define-data-var next-zone-id uint u1)
(define-data-var next-report-id uint u1)
(define-data-var platform-fee-percentage uint u5) ;; 5% platform fee
(define-data-var total-platform-fees uint u0)

;; Data Maps

;; Watch Zone Storage
(define-map watch-zones
  { zone-id: uint }
  {
    coordinator: principal,
    zone-name: (string-ascii 50),
    active: bool,
    reward-pool: uint,
    reward-per-report: uint,
    validation-threshold: uint,
    total-reports: uint,
    approved-reports: uint,
    created-at: uint
  }
)

;; Zone Validators
(define-map zone-validators
  { zone-id: uint, validator: principal }
  { authorized: bool, validations-count: uint }
)

;; Incident Reports
(define-map reports
  { report-id: uint }
  {
    zone-id: uint,
    reporter: principal,
    category: uint,
    description: (string-utf8 500),
    timestamp: uint,
    validation-count: uint,
    status: uint,
    reward-claimed: bool
  }
)

;; Report Validations Tracking
(define-map report-validations
  { report-id: uint, validator: principal }
  { validated: bool, validation-timestamp: uint }
)

;; User Token Balances
(define-map user-balances
  { user: principal }
  {
    token-balance: uint,
    total-reports-submitted: uint,
    successful-reports: uint,
    total-earned: uint,
    total-redeemed: uint
  }
)

;; User Report Tracking (prevents spam)
(define-map user-zone-reports
  { user: principal, zone-id: uint }
  { report-count: uint, last-report-height: uint }
)

;; Redemption History
(define-map redemption-history
  { user: principal, redemption-id: uint }
  { amount: uint, timestamp: uint, description: (string-utf8 200) }
)

(define-data-var next-redemption-id uint u1)

;; Private Functions

(define-private (calculate-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee-percentage)) u100)
)

(define-private (distribute-reward (reporter principal) (amount uint))
  (let
    (
      (current-balance (default-to
        { token-balance: u0, total-reports-submitted: u0, successful-reports: u0, total-earned: u0, total-redeemed: u0 }
        (map-get? user-balances { user: reporter })
      ))
      (fee (calculate-platform-fee amount))
      (net-reward (- amount fee))
    )
    (map-set user-balances
      { user: reporter }
      {
        token-balance: (+ (get token-balance current-balance) net-reward),
        total-reports-submitted: (get total-reports-submitted current-balance),
        successful-reports: (+ (get successful-reports current-balance) u1),
        total-earned: (+ (get total-earned current-balance) net-reward),
        total-redeemed: (get total-redeemed current-balance)
      }
    )
    (var-set total-platform-fees (+ (var-get total-platform-fees) fee))
    (ok net-reward)
  )
)

;; Public Functions

;; Create a new watch zone
(define-public (create-watch-zone (zone-name (string-ascii 50)) (reward-per-report uint) (validation-threshold uint))
  (let
    (
      (zone-id (var-get next-zone-id))
    )
    (asserts! (> reward-per-report u0) err-invalid-amount)
    (asserts! (> validation-threshold u0) err-invalid-amount)
    (asserts! (<= validation-threshold u10) err-invalid-amount)
    (map-set watch-zones
      { zone-id: zone-id }
      {
        coordinator: tx-sender,
        zone-name: zone-name,
        active: true,
        reward-pool: u0,
        reward-per-report: reward-per-report,
        validation-threshold: validation-threshold,
        total-reports: u0,
        approved-reports: u0,
        created-at: stacks-block-height
      }
    )
    (var-set next-zone-id (+ zone-id u1))
    (ok zone-id)
  )
)

;; Fund a watch zone reward pool
(define-public (fund-zone (zone-id uint) (amount uint))
  (let
    (
      (zone (unwrap! (map-get? watch-zones { zone-id: zone-id }) err-not-found))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (map-set watch-zones
      { zone-id: zone-id }
      (merge zone { reward-pool: (+ (get reward-pool zone) amount) })
    )
    (ok true)
  )
)

;; Add validator to a zone
(define-public (add-validator (zone-id uint) (validator principal))
  (let
    (
      (zone (unwrap! (map-get? watch-zones { zone-id: zone-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get coordinator zone)) err-unauthorized)
    (asserts! (is-none (map-get? zone-validators { zone-id: zone-id, validator: validator })) err-already-exists)
    (map-set zone-validators
      { zone-id: zone-id, validator: validator }
      { authorized: true, validations-count: u0 }
    )
    (ok true)
  )
)

;; Remove validator from a zone
(define-public (remove-validator (zone-id uint) (validator principal))
  (let
    (
      (zone (unwrap! (map-get? watch-zones { zone-id: zone-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get coordinator zone)) err-unauthorized)
    (map-delete zone-validators { zone-id: zone-id, validator: validator })
    (ok true)
  )
)

;; Submit an incident report
(define-public (submit-report (zone-id uint) (category uint) (description (string-utf8 500)))
  (let
    (
      (zone (unwrap! (map-get? watch-zones { zone-id: zone-id }) err-not-found))
      (report-id (var-get next-report-id))
      (user-stats (default-to
        { token-balance: u0, total-reports-submitted: u0, successful-reports: u0, total-earned: u0, total-redeemed: u0 }
        (map-get? user-balances { user: tx-sender })
      ))
      (user-zone-stats (default-to
        { report-count: u0, last-report-height: u0 }
        (map-get? user-zone-reports { user: tx-sender, zone-id: zone-id })
      ))
    )
    (asserts! (get active zone) err-zone-inactive)
    (asserts! (and (>= category category-suspicious-activity) (<= category category-other)) err-invalid-amount)
    (map-set reports
      { report-id: report-id }
      {
        zone-id: zone-id,
        reporter: tx-sender,
        category: category,
        description: description,
        timestamp: stacks-block-height,
        validation-count: u0,
        status: status-pending,
        reward-claimed: false
      }
    )
    (map-set watch-zones
      { zone-id: zone-id }
      (merge zone { total-reports: (+ (get total-reports zone) u1) })
    )
    (map-set user-balances
      { user: tx-sender }
      (merge user-stats { total-reports-submitted: (+ (get total-reports-submitted user-stats) u1) })
    )
    (map-set user-zone-reports
      { user: tx-sender, zone-id: zone-id }
      {
        report-count: (+ (get report-count user-zone-stats) u1),
        last-report-height: stacks-block-height
      }
    )
    (var-set next-report-id (+ report-id u1))
    (ok report-id)
  )
)

;; Validate a report
(define-public (validate-report (report-id uint) (approve bool))
  (let
    (
      (report (unwrap! (map-get? reports { report-id: report-id }) err-not-found))
      (zone (unwrap! (map-get? watch-zones { zone-id: (get zone-id report) }) err-not-found))
      (validator-info (unwrap! (map-get? zone-validators { zone-id: (get zone-id report), validator: tx-sender }) err-unauthorized))
      (already-validated (map-get? report-validations { report-id: report-id, validator: tx-sender }))
    )
    (asserts! (is-eq (get status report) status-pending) err-report-not-pending)
    (asserts! (get authorized validator-info) err-unauthorized)
    (asserts! (is-none already-validated) err-already-validated)
    (asserts! (not (is-eq tx-sender (get reporter report))) err-cannot-self-validate)
    (map-set report-validations
      { report-id: report-id, validator: tx-sender }
      { validated: approve, validation-timestamp: stacks-block-height }
    )
    (map-set zone-validators
      { zone-id: (get zone-id report), validator: tx-sender }
      (merge validator-info { validations-count: (+ (get validations-count validator-info) u1) })
    )
    (let
      (
        (new-validation-count (+ (get validation-count report) u1))
      )
      (if approve
        (begin
          (map-set reports
            { report-id: report-id }
            (merge report { validation-count: new-validation-count })
          )
          (if (>= new-validation-count (get validation-threshold zone))
            (begin
              (asserts! (>= (get reward-pool zone) (get reward-per-report zone)) err-insufficient-pool)
              (map-set reports
                { report-id: report-id }
                (merge report { status: status-approved, validation-count: new-validation-count, reward-claimed: true })
              )
              (map-set watch-zones
                { zone-id: (get zone-id report) }
                (merge zone {
                  reward-pool: (- (get reward-pool zone) (get reward-per-report zone)),
                  approved-reports: (+ (get approved-reports zone) u1)
                })
              )
              (unwrap! (distribute-reward (get reporter report) (get reward-per-report zone)) err-insufficient-pool)
              (ok { approved: true, reward-distributed: true })
            )
            (ok { approved: true, reward-distributed: false })
          )
        )
        (begin
          (map-set reports
            { report-id: report-id }
            (merge report { status: status-rejected, validation-count: new-validation-count })
          )
          (ok { approved: false, reward-distributed: false })
        )
      )
    )
  )
)

;; Redeem tokens for rewards
(define-public (redeem-tokens (amount uint) (redemption-description (string-utf8 200)))
  (let
    (
      (user-data (unwrap! (map-get? user-balances { user: tx-sender }) err-not-found))
      (redemption-id (var-get next-redemption-id))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (>= (get token-balance user-data) amount) err-insufficient-balance)
    (map-set user-balances
      { user: tx-sender }
      (merge user-data {
        token-balance: (- (get token-balance user-data) amount),
        total-redeemed: (+ (get total-redeemed user-data) amount)
      })
    )
    (map-set redemption-history
      { user: tx-sender, redemption-id: redemption-id }
      { amount: amount, timestamp: stacks-block-height, description: redemption-description }
    )
    (var-set next-redemption-id (+ redemption-id u1))
    (ok redemption-id)
  )
)

;; Toggle zone active status
(define-public (toggle-zone-status (zone-id uint))
  (let
    (
      (zone (unwrap! (map-get? watch-zones { zone-id: zone-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get coordinator zone)) err-unauthorized)
    (map-set watch-zones
      { zone-id: zone-id }
      (merge zone { active: (not (get active zone)) })
    )
    (ok (not (get active zone)))
  )
)

;; Update zone reward amount
(define-public (update-reward-amount (zone-id uint) (new-reward uint))
  (let
    (
      (zone (unwrap! (map-get? watch-zones { zone-id: zone-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get coordinator zone)) err-unauthorized)
    (asserts! (> new-reward u0) err-invalid-amount)
    (map-set watch-zones
      { zone-id: zone-id }
      (merge zone { reward-per-report: new-reward })
    )
    (ok true)
  )
)

;; Update validation threshold
(define-public (update-validation-threshold (zone-id uint) (new-threshold uint))
  (let
    (
      (zone (unwrap! (map-get? watch-zones { zone-id: zone-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get coordinator zone)) err-unauthorized)
    (asserts! (and (> new-threshold u0) (<= new-threshold u10)) err-invalid-amount)
    (map-set watch-zones
      { zone-id: zone-id }
      (merge zone { validation-threshold: new-threshold })
    )
    (ok true)
  )
)

;; Update platform fee (contract owner only)
(define-public (update-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u20) err-invalid-amount)
    (var-set platform-fee-percentage new-fee)
    (ok true)
  )
)

;; Read-Only Functions

;; Get zone details
(define-read-only (get-zone-details (zone-id uint))
  (map-get? watch-zones { zone-id: zone-id })
)

;; Get report information
(define-read-only (get-report-info (report-id uint))
  (map-get? reports { report-id: report-id })
)

;; Get user balance and statistics
(define-read-only (get-user-balance (user principal))
  (map-get? user-balances { user: user })
)

;; Get validator information
(define-read-only (get-validator-info (zone-id uint) (validator principal))
  (map-get? zone-validators { zone-id: zone-id, validator: validator })
)

;; Check if user validated a report
(define-read-only (get-validation-status (report-id uint) (validator principal))
  (map-get? report-validations { report-id: report-id, validator: validator })
)

;; Get user zone statistics
(define-read-only (get-user-zone-stats (user principal) (zone-id uint))
  (map-get? user-zone-reports { user: user, zone-id: zone-id })
)

;; Get redemption history
(define-read-only (get-redemption (user principal) (redemption-id uint))
  (map-get? redemption-history { user: user, redemption-id: redemption-id })
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  {
    total-zones: (- (var-get next-zone-id) u1),
    total-reports: (- (var-get next-report-id) u1),
    platform-fee-percentage: (var-get platform-fee-percentage),
    total-platform-fees: (var-get total-platform-fees)
  }
)

;; Get next IDs
(define-read-only (get-next-zone-id)
  (var-get next-zone-id)
)

(define-read-only (get-next-report-id)
  (var-get next-report-id)
)

(define-read-only (get-contract-owner)
  contract-owner
)


