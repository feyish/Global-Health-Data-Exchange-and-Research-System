;; Global Health Data Exchange - Compensation and Incentives System
;; Handles fair compensation for health data contributors

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u300))
(define-constant ERR-INVALID-INPUT (err u301))
(define-constant ERR-INSUFFICIENT-FUNDS (err u302))
(define-constant ERR-PAYMENT-NOT-FOUND (err u303))
(define-constant ERR-ALREADY-CLAIMED (err u304))

;; Platform fee (2.5%)
(define-constant PLATFORM-FEE-BASIS-POINTS u250)

;; Data Variables
(define-data-var next-payment-id uint u1)
(define-data-var total-platform-fees uint u0)

;; Contributor Tiers and Stats
(define-map contributor-stats
  { contributor: principal }
  {
    total-contributions: uint,
    total-earnings: uint,
    quality-score: uint,
    tier: uint,  ;; 1=Bronze, 2=Silver, 3=Gold, 4=Platinum, 5=Diamond
    referrals: uint
  }
)

;; Payment Records
(define-map payments
  { payment-id: uint }
  {
    contributor: principal,
    researcher: principal,
    gross-amount: uint,
    net-amount: uint,
    platform-fee: uint,
    tier-bonus: uint,
    status: uint,  ;; 1=Pending, 2=Available, 3=Claimed, 4=Disputed
    created-date: uint,
    claim-date: (optional uint),
    data-quality-score: uint
  }
)

;; Research Funding Pool
(define-map research-funding
  { project-id: uint }
  {
    researcher: principal,
    total-budget: uint,
    allocated: uint,
    remaining: uint,
    active: bool
  }
)

;; Tier Requirements and Bonuses
(define-map tier-requirements
  { tier: uint }
  {
    min-contributions: uint,
    min-quality-score: uint,
    min-earnings: uint,
    bonus-multiplier: uint  ;; Basis points (10000 = 100%)
  }
)

;; Private Functions
(define-private (calculate-platform-fee (amount uint))
  (/ (* amount PLATFORM-FEE-BASIS-POINTS) u10000)
)

(define-private (calculate-tier-bonus (base-amount uint) (tier uint))
  (let ((tier-info (unwrap-panic (map-get? tier-requirements { tier: tier }))))
    (/ (* base-amount (get bonus-multiplier tier-info)) u10000)
  )
)

(define-private (determine-contributor-tier (contributions uint) (quality-score uint) (earnings uint))
  (if (and (>= contributions u250) (>= quality-score u95) (>= earnings u50000))
    u5  ;; Diamond
    (if (and (>= contributions u100) (>= quality-score u90) (>= earnings u15000))
      u4  ;; Platinum
      (if (and (>= contributions u50) (>= quality-score u80) (>= earnings u5000))
        u3  ;; Gold
        (if (and (>= contributions u10) (>= quality-score u70) (>= earnings u1000))
          u2  ;; Silver
          u1  ;; Bronze
        )
      )
    )
  )
)

(define-private (update-contributor-tier (contributor principal))
  (let ((stats (default-to
                 { total-contributions: u0, total-earnings: u0, quality-score: u50, tier: u1, referrals: u0 }
                 (map-get? contributor-stats { contributor: contributor }))))
    (let ((new-tier (determine-contributor-tier
                      (get total-contributions stats)
                      (get quality-score stats)
                      (get total-earnings stats))))
      (map-set contributor-stats
        { contributor: contributor }
        (merge stats { tier: new-tier })
      )
      new-tier
    )
  )
)

;; Public Functions

;; Create payment for data contribution
(define-public (create-payment (contributor principal) (gross-amount uint) (quality-score uint))
  (let (
    (payment-id (var-get next-payment-id))
    (platform-fee (calculate-platform-fee gross-amount))
    (net-amount (- gross-amount platform-fee))
    (contributor-tier (update-contributor-tier contributor))
    (tier-bonus (calculate-tier-bonus net-amount contributor-tier))
  )
    (asserts! (> gross-amount u0) ERR-INVALID-INPUT)
    (asserts! (<= quality-score u100) ERR-INVALID-INPUT)

    (map-set payments
      { payment-id: payment-id }
      {
        contributor: contributor,
        researcher: tx-sender,
        gross-amount: gross-amount,
        net-amount: net-amount,
        platform-fee: platform-fee,
        tier-bonus: tier-bonus,
        status: u1,  ;; Pending
        created-date: block-height,
        claim-date: none,
        data-quality-score: quality-score
      }
    )

    ;; Update platform fees
    (var-set total-platform-fees (+ (var-get total-platform-fees) platform-fee))
    (var-set next-payment-id (+ payment-id u1))

    (ok payment-id)
  )
)

;; Approve payment (moves from Pending to Available)
(define-public (approve-payment (payment-id uint))
  (let ((payment (unwrap! (map-get? payments { payment-id: payment-id }) ERR-PAYMENT-NOT-FOUND)))
    (asserts! (is-eq (get researcher payment) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status payment) u1) ERR-INVALID-INPUT)  ;; Must be Pending

    ;; Wait 1 day before payment becomes available
    (asserts! (> block-height (+ (get created-date payment) u144)) ERR-INVALID-INPUT)

    (map-set payments
      { payment-id: payment-id }
      (merge payment { status: u2 })  ;; Available
    )
    (ok true)
  )
)

;; Claim payment
(define-public (claim-payment (payment-id uint))
  (let ((payment (unwrap! (map-get? payments { payment-id: payment-id }) ERR-PAYMENT-NOT-FOUND)))
    (asserts! (is-eq (get contributor payment) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status payment) u2) ERR-INVALID-INPUT)  ;; Must be Available

    (let (
      (final-amount (+ (get net-amount payment) (get tier-bonus payment)))
      (stats (default-to
               { total-contributions: u0, total-earnings: u0, quality-score: u50, tier: u1, referrals: u0 }
               (map-get? contributor-stats { contributor: tx-sender })))
    )
      ;; Update payment status
      (map-set payments
        { payment-id: payment-id }
        (merge payment {
          status: u3,  ;; Claimed
          claim-date: (some block-height)
        })
      )

      ;; Update contributor stats
      (map-set contributor-stats
        { contributor: tx-sender }
        (merge stats {
          total-contributions: (+ (get total-contributions stats) u1),
          total-earnings: (+ (get total-earnings stats) final-amount),
          quality-score: (/ (+ (* (get quality-score stats) (get total-contributions stats)) (get data-quality-score payment)) (+ (get total-contributions stats) u1))
        })
      )

      (ok final-amount)
    )
  )
)

;; Create research funding pool
(define-public (create-research-funding (project-id uint) (budget uint))
  (begin
    (asserts! (> budget u0) ERR-INVALID-INPUT)

    (map-set research-funding
      { project-id: project-id }
      {
        researcher: tx-sender,
        total-budget: budget,
        allocated: u0,
        remaining: budget,
        active: true
      }
    )
    (ok true)
  )
)

;; Allocate funding for payments
(define-public (allocate-funding (project-id uint) (amount uint))
  (let ((funding (unwrap! (map-get? research-funding { project-id: project-id }) ERR-PAYMENT-NOT-FOUND)))
    (asserts! (is-eq (get researcher funding) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (get active funding) ERR-INVALID-INPUT)
    (asserts! (<= amount (get remaining funding)) ERR-INSUFFICIENT-FUNDS)

    (map-set research-funding
      { project-id: project-id }
      (merge funding {
        allocated: (+ (get allocated funding) amount),
        remaining: (- (get remaining funding) amount)
      })
    )
    (ok true)
  )
)

;; Initialize tier requirements
(define-public (initialize-tier-system)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)

    ;; Bronze Tier
    (map-set tier-requirements { tier: u1 }
      { min-contributions: u1, min-quality-score: u50, min-earnings: u0, bonus-multiplier: u10000 })

    ;; Silver Tier
    (map-set tier-requirements { tier: u2 }
      { min-contributions: u10, min-quality-score: u70, min-earnings: u1000, bonus-multiplier: u11000 })

    ;; Gold Tier
    (map-set tier-requirements { tier: u3 }
      { min-contributions: u50, min-quality-score: u80, min-earnings: u5000, bonus-multiplier: u12500 })

    ;; Platinum Tier
    (map-set tier-requirements { tier: u4 }
      { min-contributions: u100, min-quality-score: u90, min-earnings: u15000, bonus-multiplier: u15000 })

    ;; Diamond Tier
    (map-set tier-requirements { tier: u5 }
      { min-contributions: u250, min-quality-score: u95, min-earnings: u50000, bonus-multiplier: u20000 })

    (ok true)
  )
)

;; Add referral bonus
(define-public (add-referral (referrer principal))
  (let ((stats (default-to
                 { total-contributions: u0, total-earnings: u0, quality-score: u50, tier: u1, referrals: u0 }
                 (map-get? contributor-stats { contributor: referrer }))))
    (map-set contributor-stats
      { contributor: referrer }
      (merge stats { referrals: (+ (get referrals stats) u1) })
    )
    (ok true)
  )
)

;; Read-only functions
(define-read-only (get-payment (payment-id uint))
  (map-get? payments { payment-id: payment-id })
)

(define-read-only (get-contributor-stats (contributor principal))
  (map-get? contributor-stats { contributor: contributor })
)

(define-read-only (get-research-funding (project-id uint))
  (map-get? research-funding { project-id: project-id })
)

(define-read-only (get-tier-requirements (tier uint))
  (map-get? tier-requirements { tier: tier })
)

(define-read-only (get-platform-fees)
  (var-get total-platform-fees)
)
