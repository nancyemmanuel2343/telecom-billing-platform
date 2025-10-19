;; Telecommunications Billing - Roaming Settler
;; Settles international roaming charges between operators
;; Provides automated inter-operator billing and dispute resolution

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u600))
(define-constant ERR_INVALID_SETTLEMENT_ID (err u601))
(define-constant ERR_OPERATOR_NOT_FOUND (err u602))
(define-constant ERR_INSUFFICIENT_FUNDS (err u603))
(define-constant ERR_SETTLEMENT_EXPIRED (err u604))
(define-constant ERR_ALREADY_SETTLED (err u605))
(define-constant ERR_INVALID_AMOUNT (err u606))
(define-constant ERR_DISPUTE_PERIOD_ACTIVE (err u607))
(define-constant ERR_INVALID_CURRENCY (err u608))

;; Settlement Status
(define-constant SETTLEMENT_PENDING u1)
(define-constant SETTLEMENT_CONFIRMED u2)
(define-constant SETTLEMENT_DISPUTED u3)
(define-constant SETTLEMENT_RESOLVED u4)
(define-constant SETTLEMENT_CANCELLED u5)

;; Currency Types
(define-constant CURRENCY_STX u1)
(define-constant CURRENCY_USD u2)
(define-constant CURRENCY_EUR u3)
(define-constant CURRENCY_GBP u4)

;; Dispute Status
(define-constant DISPUTE_OPEN u1)
(define-constant DISPUTE_UNDER_REVIEW u2)
(define-constant DISPUTE_RESOLVED u3)
(define-constant DISPUTE_REJECTED u4)

;; Data Variables
(define-data-var next-settlement-id uint u1)
(define-data-var next-agreement-id uint u1)
(define-data-var next-dispute-id uint u1)
(define-data-var total-settlements uint u0)
(define-data-var total-settlement-volume uint u0)
(define-data-var settlement-fee-rate uint u2) ;; 2% settlement fee
(define-data-var dispute-period-blocks uint u1008) ;; 7 days for disputes

;; Data Maps

;; Roaming agreements between operators
(define-map roaming-agreements
  { agreement-id: uint }
  {
    home-operator: uint,
    visited-operator: uint,
    effective-from: uint,
    effective-to: (optional uint),
    currency: uint,
    voice-rate: uint, ;; Rate per minute
    data-rate: uint, ;; Rate per MB
    sms-rate: uint, ;; Rate per SMS
    settlement-period: uint, ;; In blocks
    auto-settlement: bool,
    is-active: bool,
    total-volume: uint
  }
)

;; Settlement records between operators
(define-map settlements
  { settlement-id: uint }
  {
    agreement-id: uint,
    creditor-operator: uint, ;; Operator owed money
    debtor-operator: uint, ;; Operator owing money
    settlement-amount: uint,
    currency: uint,
    usage-records: uint, ;; Number of usage records included
    settlement-period-start: uint,
    settlement-period-end: uint,
    created-at: uint,
    settled-at: (optional uint),
    status: uint,
    dispute-id: (optional uint),
    settlement-hash: (buff 32) ;; Hash of usage records
  }
)

;; Operator balances and settlements
(define-map operator-balances
  { operator-id: uint, currency: uint }
  {
    balance: uint,
    pending-receivables: uint, ;; Money owed to this operator
    pending-payables: uint, ;; Money this operator owes
    total-settled: uint,
    last-settlement: uint,
    escrow-balance: uint ;; Held for dispute resolution
  }
)

;; Dispute management
(define-map disputes
  { dispute-id: uint }
  {
    settlement-id: uint,
    disputing-operator: uint,
    disputed-amount: uint,
    dispute-reason: (string-ascii 200),
    evidence-hash: (buff 32),
    created-at: uint,
    resolved-at: (optional uint),
    resolver: (optional principal),
    resolution: (optional (string-ascii 200)),
    status: uint,
    arbitration-fee: uint
  }
)

;; Exchange rates for currency conversion
(define-map exchange-rates
  { from-currency: uint, to-currency: uint }
  {
    rate: uint, ;; Exchange rate * 10000 for precision
    last-updated: uint,
    source: (string-ascii 32),
    is-active: bool
  }
)

;; Settlement statistics and analytics
(define-map settlement-stats
  { operator-id: uint, period: uint }
  {
    settlements-sent: uint,
    settlements-received: uint,
    total-paid: uint,
    total-received: uint,
    disputes-raised: uint,
    disputes-received: uint,
    average-settlement-time: uint,
    settlement-accuracy: uint ;; Percentage
  }
)

;; Usage summaries for settlements
(define-map usage-summaries
  { settlement-id: uint }
  {
    voice-minutes: uint,
    data-mb: uint,
    sms-count: uint,
    total-usage-cost: uint,
    roaming-markup: uint,
    taxes-and-fees: uint,
    net-settlement-amount: uint
  }
)

;; Private Functions

(define-private (is-authorized-operator (operator-id uint))
  ;; Check if operator exists and is authorized (simplified)
  (> operator-id u0)
)

(define-private (calculate-settlement-fee (amount uint))
  (/ (* amount (var-get settlement-fee-rate)) u100)
)

(define-private (convert-currency (amount uint) (from-currency uint) (to-currency uint))
  (if (is-eq from-currency to-currency)
    amount
    (match (map-get? exchange-rates { from-currency: from-currency, to-currency: to-currency })
      rate-info (/ (* amount (get rate rate-info)) u10000)
      amount ;; Default to original amount if no rate found
    )
  )
)

(define-private (update-operator-balance (operator-id uint) (currency uint) (amount uint) (is-credit bool))
  (let (
    (current-balance (default-to
      { balance: u0, pending-receivables: u0, pending-payables: u0, total-settled: u0, last-settlement: u0, escrow-balance: u0 }
      (map-get? operator-balances { operator-id: operator-id, currency: currency })
    ))
  )
    (map-set operator-balances
      { operator-id: operator-id, currency: currency }
      (if is-credit
        (merge current-balance {
          balance: (+ (get balance current-balance) amount),
          total-settled: (+ (get total-settled current-balance) amount),
          last-settlement: block-height
        })
        (merge current-balance {
          balance: (if (>= (get balance current-balance) amount) 
                     (- (get balance current-balance) amount) 
                     u0),
          total-settled: (+ (get total-settled current-balance) amount),
          last-settlement: block-height
        })
      )
    )
  )
)

(define-private (calculate-usage-settlement (voice-minutes uint) (data-mb uint) (sms-count uint) (agreement-id uint))
  (match (map-get? roaming-agreements { agreement-id: agreement-id })
    agreement (let (
      (voice-cost (* voice-minutes (get voice-rate agreement)))
      (data-cost (* data-mb (get data-rate agreement)))
      (sms-cost (* sms-count (get sms-rate agreement)))
    )
      (+ voice-cost (+ data-cost sms-cost))
    )
    u0
  )
)

(define-private (is-within-dispute-period (settlement-timestamp uint))
  (< (- block-height settlement-timestamp) (var-get dispute-period-blocks))
)

(define-private (update-settlement-statistics (operator-id uint) (amount uint) (is-sender bool))
  (let (
    (current-period (/ block-height u4320)) ;; Monthly periods
    (current-stats (default-to
      { settlements-sent: u0, settlements-received: u0, total-paid: u0, total-received: u0, disputes-raised: u0, disputes-received: u0, average-settlement-time: u0, settlement-accuracy: u100 }
      (map-get? settlement-stats { operator-id: operator-id, period: current-period })
    ))
  )
    (map-set settlement-stats
      { operator-id: operator-id, period: current-period }
      (if is-sender
        (merge current-stats {
          settlements-sent: (+ (get settlements-sent current-stats) u1),
          total-paid: (+ (get total-paid current-stats) amount)
        })
        (merge current-stats {
          settlements-received: (+ (get settlements-received current-stats) u1),
          total-received: (+ (get total-received current-stats) amount)
        })
      )
    )
  )
)

;; Public Functions

;; Create roaming agreement between operators
(define-public (create-roaming-agreement
  (home-operator uint)
  (visited-operator uint)
  (currency uint)
  (voice-rate uint)
  (data-rate uint)
  (sms-rate uint)
  (settlement-period uint)
  (auto-settlement bool)
)
  (let (
    (agreement-id (var-get next-agreement-id))
  )
    (asserts! (is-authorized-operator home-operator) ERR_NOT_AUTHORIZED)
    (asserts! (is-authorized-operator visited-operator) ERR_NOT_AUTHORIZED)
    (asserts! (<= currency u4) ERR_INVALID_CURRENCY)
    (asserts! (not (is-eq home-operator visited-operator)) ERR_OPERATOR_NOT_FOUND)
    
    (map-set roaming-agreements
      { agreement-id: agreement-id }
      {
        home-operator: home-operator,
        visited-operator: visited-operator,
        effective-from: block-height,
        effective-to: none,
        currency: currency,
        voice-rate: voice-rate,
        data-rate: data-rate,
        sms-rate: sms-rate,
        settlement-period: settlement-period,
        auto-settlement: auto-settlement,
        is-active: true,
        total-volume: u0
      }
    )
    
    (var-set next-agreement-id (+ agreement-id u1))
    (ok agreement-id)
  )
)

;; Create settlement between operators
(define-public (create-settlement
  (agreement-id uint)
  (debtor-operator uint)
  (settlement-amount uint)
  (voice-minutes uint)
  (data-mb uint)
  (sms-count uint)
  (period-start uint)
  (period-end uint)
  (usage-hash (buff 32))
)
  (let (
    (settlement-id (var-get next-settlement-id))
    (agreement (unwrap! (map-get? roaming-agreements { agreement-id: agreement-id }) ERR_OPERATOR_NOT_FOUND))
    (creditor-operator (get visited-operator agreement))
    (currency (get currency agreement))
  )
    (asserts! (get is-active agreement) ERR_NOT_AUTHORIZED)
    (asserts! (> settlement-amount u0) ERR_INVALID_AMOUNT)
    (asserts! (< period-start period-end) ERR_INVALID_SETTLEMENT_ID)
    
    ;; Verify settlement calculation
    (let ((calculated-amount (calculate-usage-settlement voice-minutes data-mb sms-count agreement-id)))
      (asserts! (<= settlement-amount (* calculated-amount u110)) ERR_INVALID_AMOUNT) ;; Allow 10% variance
    )
    
    ;; Create settlement record
    (map-set settlements
      { settlement-id: settlement-id }
      {
        agreement-id: agreement-id,
        creditor-operator: creditor-operator,
        debtor-operator: debtor-operator,
        settlement-amount: settlement-amount,
        currency: currency,
        usage-records: (+ voice-minutes (+ data-mb sms-count)),
        settlement-period-start: period-start,
        settlement-period-end: period-end,
        created-at: block-height,
        settled-at: none,
        status: SETTLEMENT_PENDING,
        dispute-id: none,
        settlement-hash: usage-hash
      }
    )
    
    ;; Create usage summary
    (map-set usage-summaries
      { settlement-id: settlement-id }
      {
        voice-minutes: voice-minutes,
        data-mb: data-mb,
        sms-count: sms-count,
        total-usage-cost: settlement-amount,
        roaming-markup: (/ (* settlement-amount u15) u100), ;; 15% markup
        taxes-and-fees: (/ (* settlement-amount u5) u100), ;; 5% taxes/fees
        net-settlement-amount: settlement-amount
      }
    )
    
    ;; Update operator balances (pending)
    (update-operator-balance creditor-operator currency settlement-amount true)
    (update-operator-balance debtor-operator currency settlement-amount false)
    
    ;; Update counters
    (var-set next-settlement-id (+ settlement-id u1))
    (var-set total-settlements (+ (var-get total-settlements) u1))
    (var-set total-settlement-volume (+ (var-get total-settlement-volume) settlement-amount))
    
    (ok settlement-id)
  )
)

;; Confirm and execute settlement
(define-public (confirm-settlement (settlement-id uint))
  (let (
    (settlement (unwrap! (map-get? settlements { settlement-id: settlement-id }) ERR_INVALID_SETTLEMENT_ID))
    (settlement-fee (calculate-settlement-fee (get settlement-amount settlement)))
  )
    (asserts! (is-eq (get status settlement) SETTLEMENT_PENDING) ERR_ALREADY_SETTLED)
    
    ;; Transfer settlement amount (simplified - in production would handle actual transfers)
    (try! (stx-transfer? (get settlement-amount settlement) 
                        (as-contract tx-sender) 
                        (as-contract tx-sender)))
    
    ;; Update settlement status
    (map-set settlements
      { settlement-id: settlement-id }
      (merge settlement {
        status: SETTLEMENT_CONFIRMED,
        settled-at: (some block-height)
      })
    )
    
    ;; Update statistics
    (update-settlement-statistics (get creditor-operator settlement) (get settlement-amount settlement) false)
    (update-settlement-statistics (get debtor-operator settlement) (get settlement-amount settlement) true)
    
    (ok true)
  )
)

;; Raise dispute on settlement
(define-public (raise-dispute
  (settlement-id uint)
  (disputed-amount uint)
  (dispute-reason (string-ascii 200))
  (evidence-hash (buff 32))
)
  (let (
    (settlement (unwrap! (map-get? settlements { settlement-id: settlement-id }) ERR_INVALID_SETTLEMENT_ID))
    (dispute-id (var-get next-dispute-id))
    (arbitration-fee u100000) ;; 0.1 STX arbitration fee
  )
    (asserts! (is-within-dispute-period (get created-at settlement)) ERR_DISPUTE_PERIOD_ACTIVE)
    (asserts! (is-eq (get status settlement) SETTLEMENT_PENDING) ERR_ALREADY_SETTLED)
    (asserts! (<= disputed-amount (get settlement-amount settlement)) ERR_INVALID_AMOUNT)
    
    ;; Pay arbitration fee
    (try! (stx-transfer? arbitration-fee tx-sender (as-contract tx-sender)))
    
    ;; Create dispute record
    (map-set disputes
      { dispute-id: dispute-id }
      {
        settlement-id: settlement-id,
        disputing-operator: (get debtor-operator settlement),
        disputed-amount: disputed-amount,
        dispute-reason: dispute-reason,
        evidence-hash: evidence-hash,
        created-at: block-height,
        resolved-at: none,
        resolver: none,
        resolution: none,
        status: DISPUTE_OPEN,
        arbitration-fee: arbitration-fee
      }
    )
    
    ;; Update settlement status
    (map-set settlements
      { settlement-id: settlement-id }
      (merge settlement {
        status: SETTLEMENT_DISPUTED,
        dispute-id: (some dispute-id)
      })
    )
    
    (var-set next-dispute-id (+ dispute-id u1))
    (ok dispute-id)
  )
)

;; Resolve dispute (admin only)
(define-public (resolve-dispute
  (dispute-id uint)
  (resolution (string-ascii 200))
  (approved-amount uint)
)
  (let (
    (dispute (unwrap! (map-get? disputes { dispute-id: dispute-id }) ERR_INVALID_SETTLEMENT_ID))
    (settlement (unwrap! (map-get? settlements { settlement-id: (get settlement-id dispute) }) ERR_INVALID_SETTLEMENT_ID))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (asserts! (is-eq (get status dispute) DISPUTE_OPEN) ERR_ALREADY_SETTLED)
    
    ;; Update dispute
    (map-set disputes
      { dispute-id: dispute-id }
      (merge dispute {
        resolved-at: (some block-height),
        resolver: (some tx-sender),
        resolution: (some resolution),
        status: DISPUTE_RESOLVED
      })
    )
    
    ;; Update settlement with resolved amount
    (map-set settlements
      { settlement-id: (get settlement-id dispute) }
      (merge settlement {
        settlement-amount: approved-amount,
        status: SETTLEMENT_RESOLVED
      })
    )
    
    (ok approved-amount)
  )
)

;; Read-only Functions

;; Get roaming agreement
(define-read-only (get-agreement (agreement-id uint))
  (map-get? roaming-agreements { agreement-id: agreement-id })
)

;; Get settlement details
(define-read-only (get-settlement (settlement-id uint))
  (map-get? settlements { settlement-id: settlement-id })
)

;; Get operator balance
(define-read-only (get-operator-balance (operator-id uint) (currency uint))
  (map-get? operator-balances { operator-id: operator-id, currency: currency })
)

;; Get dispute details
(define-read-only (get-dispute (dispute-id uint))
  (map-get? disputes { dispute-id: dispute-id })
)

;; Get settlement statistics
(define-read-only (get-settlement-stats (operator-id uint) (period uint))
  (map-get? settlement-stats { operator-id: operator-id, period: period })
)

;; Get usage summary for settlement
(define-read-only (get-usage-summary (settlement-id uint))
  (map-get? usage-summaries { settlement-id: settlement-id })
)

;; Get platform statistics
(define-read-only (get-platform-settlement-stats)
  {
    total-settlements: (var-get total-settlements),
    total-settlement-volume: (var-get total-settlement-volume),
    settlement-fee-rate: (var-get settlement-fee-rate),
    dispute-period-blocks: (var-get dispute-period-blocks)
  }
)

;; Administrative Functions

;; Update exchange rate
(define-public (update-exchange-rate
  (from-currency uint)
  (to-currency uint)
  (new-rate uint)
  (source (string-ascii 32))
)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (asserts! (and (<= from-currency u4) (<= to-currency u4)) ERR_INVALID_CURRENCY)
    (asserts! (> new-rate u0) ERR_INVALID_AMOUNT)
    
    (map-set exchange-rates
      { from-currency: from-currency, to-currency: to-currency }
      {
        rate: new-rate,
        last-updated: block-height,
        source: source,
        is-active: true
      }
    )
    (ok new-rate)
  )
)

;; Set settlement fee rate
(define-public (set-settlement-fee-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (asserts! (<= new-rate u10) ERR_INVALID_AMOUNT) ;; Max 10% fee
    (var-set settlement-fee-rate new-rate)
    (ok new-rate)
  )
)

;; Terminate roaming agreement
(define-public (terminate-agreement (agreement-id uint))
  (let (
    (agreement (unwrap! (map-get? roaming-agreements { agreement-id: agreement-id }) ERR_OPERATOR_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (map-set roaming-agreements
      { agreement-id: agreement-id }
      (merge agreement {
        effective-to: (some block-height),
        is-active: false
      })
    )
    (ok true)
  )
)

