;; Telecommunications Billing - Usage Recorder
;; Records voice, data, and messaging usage across networks
;; Provides real-time usage tracking and billing calculation

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u500))
(define-constant ERR_INVALID_USAGE_TYPE (err u501))
(define-constant ERR_INVALID_DURATION (err u502))
(define-constant ERR_INVALID_DATA_AMOUNT (err u503))
(define-constant ERR_SUBSCRIBER_NOT_FOUND (err u504))
(define-constant ERR_RATE_NOT_FOUND (err u505))
(define-constant ERR_INSUFFICIENT_BALANCE (err u506))
(define-constant ERR_INVALID_NETWORK (err u507))

;; Usage Types
(define-constant USAGE_VOICE u1)
(define-constant USAGE_DATA u2)
(define-constant USAGE_SMS u3)
(define-constant USAGE_MMS u4)
(define-constant USAGE_INTERNATIONAL u5)

;; Network Types
(define-constant NETWORK_HOME u1)
(define-constant NETWORK_ROAMING u2)
(define-constant NETWORK_PARTNER u3)

;; Quality of Service Levels
(define-constant QOS_BASIC u1)
(define-constant QOS_PREMIUM u2)
(define-constant QOS_ENTERPRISE u3)

;; Data Variables
(define-data-var next-subscriber-id uint u1)
(define-data-var next-usage-id uint u1)
(define-data-var total-subscribers uint u0)
(define-data-var total-usage-records uint u0)
(define-data-var platform-fee-rate uint u1) ;; 1% platform fee

;; Data Maps

;; Subscriber accounts and balances
(define-map subscribers
  { subscriber-id: uint }
  {
    phone-number: (string-ascii 20),
    operator-id: uint,
    account-type: uint, ;; 1: Prepaid, 2: Postpaid
    balance: uint, ;; In microstx for prepaid
    credit-limit: uint, ;; For postpaid accounts
    current-usage: uint, ;; Current billing cycle usage
    status: uint, ;; 1: Active, 2: Suspended, 3: Terminated
    registration-date: uint,
    last-activity: uint
  }
)

;; Phone number to subscriber ID mapping
(define-map phone-lookup
  { phone-number: (string-ascii 20) }
  { subscriber-id: uint }
)

;; Usage records for all services
(define-map usage-records
  { usage-id: uint }
  {
    subscriber-id: uint,
    usage-type: uint,
    start-time: uint,
    end-time: (optional uint),
    duration: uint, ;; In seconds for voice, count for messages
    data-amount: uint, ;; In MB for data usage
    destination: (optional (string-ascii 20)), ;; For voice/SMS
    network-type: uint,
    qos-level: uint,
    cost-per-unit: uint,
    total-cost: uint,
    billing-timestamp: uint,
    is-settled: bool
  }
)

;; Rate tables for different services
(define-map rate-tables
  { rate-id: uint }
  {
    operator-id: uint,
    usage-type: uint,
    network-type: uint,
    destination-prefix: (string-ascii 10), ;; Country/area code
    rate-per-unit: uint, ;; Cost per second, MB, or message
    qos-multiplier: uint, ;; Multiplier for premium services
    time-based-rate: bool, ;; Whether rate varies by time
    peak-rate: uint,
    off-peak-rate: uint,
    effective-from: uint,
    effective-to: (optional uint)
  }
)

;; Operator information and settings
(define-map operators
  { operator-id: uint }
  {
    operator-name: (string-ascii 64),
    country-code: (string-ascii 3),
    network-prefix: (string-ascii 5),
    is-authorized: bool,
    settlement-address: principal,
    total-subscribers: uint,
    total-revenue: uint,
    registration-date: uint
  }
)

;; Usage statistics and analytics
(define-map usage-stats
  { subscriber-id: uint, period: uint }
  {
    voice-minutes: uint,
    data-mb: uint,
    sms-count: uint,
    mms-count: uint,
    total-cost: uint,
    roaming-cost: uint,
    average-session-duration: uint,
    peak-usage-hour: uint
  }
)

;; Network quality metrics
(define-map quality-metrics
  { network-id: uint, timestamp: uint }
  {
    call-success-rate: uint, ;; Percentage
    data-throughput: uint, ;; Average Mbps
    latency: uint, ;; In milliseconds
    dropped-call-rate: uint, ;; Percentage
    network-availability: uint ;; Percentage
  }
)

;; Private Functions

(define-private (is-authorized-operator (operator-id uint))
  (default-to false (get is-authorized (map-get? operators { operator-id: operator-id })))
)

(define-private (calculate-usage-cost (usage-type uint) (amount uint) (duration uint) (network-type uint) (qos-level uint) (destination (optional (string-ascii 20))))
  (let (
    (base-rate u100) ;; Default rate in microstx
    (network-multiplier (if (is-eq network-type NETWORK_ROAMING) u3 u1))
    (qos-multiplier (if (is-eq qos-level QOS_PREMIUM) u2 u1))
    (units (if (is-eq usage-type USAGE_VOICE) 
             duration 
             (if (is-eq usage-type USAGE_DATA) amount u1)))
  )
    (* (* (* base-rate units) network-multiplier) qos-multiplier)
  )
)

(define-private (is-peak-hour (timestamp uint))
  ;; Simplified peak hour detection (block height based)
  (let ((hour-of-day (mod timestamp u144))) ;; Assuming 144 blocks per day
    (or (and (>= hour-of-day u72) (<= hour-of-day u108)) ;; Peak hours
        (and (>= hour-of-day u126) (<= hour-of-day u144)))
  )
)

(define-private (update-subscriber-balance (subscriber-id uint) (cost uint) (is-debit bool))
  (match (map-get? subscribers { subscriber-id: subscriber-id })
    subscriber (let (
      (current-balance (get balance subscriber))
      (new-balance (if is-debit 
                     (if (>= current-balance cost) (- current-balance cost) u0)
                     (+ current-balance cost)))
    )
      (map-set subscribers
        { subscriber-id: subscriber-id }
        (merge subscriber {
          balance: new-balance,
          current-usage: (if is-debit (+ (get current-usage subscriber) cost) (get current-usage subscriber)),
          last-activity: block-height
        })
      )
      (ok new-balance)
    )
    ERR_SUBSCRIBER_NOT_FOUND
  )
)

(define-private (update-usage-statistics (subscriber-id uint) (usage-type uint) (duration uint) (data-amount uint) (cost uint))
  (let (
    (current-period (/ block-height u4320)) ;; Monthly periods (30 days)
    (current-stats (default-to
      { voice-minutes: u0, data-mb: u0, sms-count: u0, mms-count: u0, total-cost: u0, roaming-cost: u0, average-session-duration: u0, peak-usage-hour: u0 }
      (map-get? usage-stats { subscriber-id: subscriber-id, period: current-period })
    ))
  )
    (map-set usage-stats
      { subscriber-id: subscriber-id, period: current-period }
      {
        voice-minutes: (if (is-eq usage-type USAGE_VOICE) (+ (get voice-minutes current-stats) (/ duration u60)) (get voice-minutes current-stats)),
        data-mb: (if (is-eq usage-type USAGE_DATA) (+ (get data-mb current-stats) data-amount) (get data-mb current-stats)),
        sms-count: (if (is-eq usage-type USAGE_SMS) (+ (get sms-count current-stats) u1) (get sms-count current-stats)),
        mms-count: (if (is-eq usage-type USAGE_MMS) (+ (get mms-count current-stats) u1) (get mms-count current-stats)),
        total-cost: (+ (get total-cost current-stats) cost),
        roaming-cost: (get roaming-cost current-stats),
        average-session-duration: (if (> duration u0) (/ (+ (* (get average-session-duration current-stats) u10) duration) u11) (get average-session-duration current-stats)),
        peak-usage-hour: (if (is-peak-hour block-height) (+ (get peak-usage-hour current-stats) u1) (get peak-usage-hour current-stats))
      }
    )
  )
)

;; Public Functions

;; Register new subscriber
(define-public (register-subscriber 
  (phone-number (string-ascii 20))
  (operator-id uint)
  (account-type uint)
  (initial-balance uint)
)
  (let (
    (subscriber-id (var-get next-subscriber-id))
  )
    (asserts! (is-authorized-operator operator-id) ERR_NOT_AUTHORIZED)
    (asserts! (is-none (map-get? phone-lookup { phone-number: phone-number })) ERR_SUBSCRIBER_NOT_FOUND)
    (asserts! (<= account-type u2) ERR_INVALID_USAGE_TYPE)
    
    ;; Create subscriber record
    (map-set subscribers
      { subscriber-id: subscriber-id }
      {
        phone-number: phone-number,
        operator-id: operator-id,
        account-type: account-type,
        balance: initial-balance,
        credit-limit: (if (is-eq account-type u2) u10000000 u0), ;; 10 STX credit limit for postpaid
        current-usage: u0,
        status: u1, ;; Active
        registration-date: block-height,
        last-activity: block-height
      }
    )
    
    ;; Create phone lookup mapping
    (map-set phone-lookup
      { phone-number: phone-number }
      { subscriber-id: subscriber-id }
    )
    
    ;; Update counters
    (var-set next-subscriber-id (+ subscriber-id u1))
    (var-set total-subscribers (+ (var-get total-subscribers) u1))
    
    (ok subscriber-id)
  )
)

;; Record voice call usage
(define-public (record-voice-call
  (phone-number (string-ascii 20))
  (destination (string-ascii 20))
  (duration uint) ;; In seconds
  (network-type uint)
  (qos-level uint)
)
  (let (
    (subscriber-lookup (unwrap! (map-get? phone-lookup { phone-number: phone-number }) ERR_SUBSCRIBER_NOT_FOUND))
    (subscriber-id (get subscriber-id subscriber-lookup))
    (usage-id (var-get next-usage-id))
    (cost (calculate-usage-cost USAGE_VOICE u0 duration network-type qos-level (some destination)))
  )
    (asserts! (> duration u0) ERR_INVALID_DURATION)
    (asserts! (<= network-type u3) ERR_INVALID_NETWORK)
    (asserts! (<= qos-level u3) ERR_INVALID_USAGE_TYPE)
    
    ;; Check balance for prepaid accounts
    (let ((subscriber (unwrap! (map-get? subscribers { subscriber-id: subscriber-id }) ERR_SUBSCRIBER_NOT_FOUND)))
      (if (is-eq (get account-type subscriber) u1) ;; Prepaid
        (asserts! (>= (get balance subscriber) cost) ERR_INSUFFICIENT_BALANCE)
        true ;; Postpaid - allow usage
      )
    )
    
    ;; Record usage
    (map-set usage-records
      { usage-id: usage-id }
      {
        subscriber-id: subscriber-id,
        usage-type: USAGE_VOICE,
        start-time: block-height,
        end-time: (some (+ block-height duration)),
        duration: duration,
        data-amount: u0,
        destination: (some destination),
        network-type: network-type,
        qos-level: qos-level,
        cost-per-unit: (/ cost duration),
        total-cost: cost,
        billing-timestamp: block-height,
        is-settled: false
      }
    )
    
    ;; Update subscriber balance and statistics
    (try! (update-subscriber-balance subscriber-id cost true))
    (update-usage-statistics subscriber-id USAGE_VOICE duration u0 cost)
    
    ;; Update counters
    (var-set next-usage-id (+ usage-id u1))
    (var-set total-usage-records (+ (var-get total-usage-records) u1))
    
    (ok usage-id)
  )
)

;; Record data usage
(define-public (record-data-usage
  (phone-number (string-ascii 20))
  (data-amount uint) ;; In MB
  (network-type uint)
  (qos-level uint)
)
  (let (
    (subscriber-lookup (unwrap! (map-get? phone-lookup { phone-number: phone-number }) ERR_SUBSCRIBER_NOT_FOUND))
    (subscriber-id (get subscriber-id subscriber-lookup))
    (usage-id (var-get next-usage-id))
    (cost (calculate-usage-cost USAGE_DATA data-amount u0 network-type qos-level none))
  )
    (asserts! (> data-amount u0) ERR_INVALID_DATA_AMOUNT)
    (asserts! (<= network-type u3) ERR_INVALID_NETWORK)
    (asserts! (<= qos-level u3) ERR_INVALID_USAGE_TYPE)
    
    ;; Check balance for prepaid accounts
    (let ((subscriber (unwrap! (map-get? subscribers { subscriber-id: subscriber-id }) ERR_SUBSCRIBER_NOT_FOUND)))
      (if (is-eq (get account-type subscriber) u1)
        (asserts! (>= (get balance subscriber) cost) ERR_INSUFFICIENT_BALANCE)
        true
      )
    )
    
    ;; Record usage
    (map-set usage-records
      { usage-id: usage-id }
      {
        subscriber-id: subscriber-id,
        usage-type: USAGE_DATA,
        start-time: block-height,
        end-time: none,
        duration: u0,
        data-amount: data-amount,
        destination: none,
        network-type: network-type,
        qos-level: qos-level,
        cost-per-unit: (/ cost data-amount),
        total-cost: cost,
        billing-timestamp: block-height,
        is-settled: false
      }
    )
    
    ;; Update subscriber balance and statistics
    (try! (update-subscriber-balance subscriber-id cost true))
    (update-usage-statistics subscriber-id USAGE_DATA u0 data-amount cost)
    
    ;; Update counters
    (var-set next-usage-id (+ usage-id u1))
    (var-set total-usage-records (+ (var-get total-usage-records) u1))
    
    (ok usage-id)
  )
)

;; Record SMS usage
(define-public (record-sms
  (phone-number (string-ascii 20))
  (destination (string-ascii 20))
  (network-type uint)
)
  (let (
    (subscriber-lookup (unwrap! (map-get? phone-lookup { phone-number: phone-number }) ERR_SUBSCRIBER_NOT_FOUND))
    (subscriber-id (get subscriber-id subscriber-lookup))
    (usage-id (var-get next-usage-id))
    (cost (calculate-usage-cost USAGE_SMS u1 u1 network-type QOS_BASIC (some destination)))
  )
    (asserts! (<= network-type u3) ERR_INVALID_NETWORK)
    
    ;; Check balance for prepaid accounts
    (let ((subscriber (unwrap! (map-get? subscribers { subscriber-id: subscriber-id }) ERR_SUBSCRIBER_NOT_FOUND)))
      (if (is-eq (get account-type subscriber) u1)
        (asserts! (>= (get balance subscriber) cost) ERR_INSUFFICIENT_BALANCE)
        true
      )
    )
    
    ;; Record usage
    (map-set usage-records
      { usage-id: usage-id }
      {
        subscriber-id: subscriber-id,
        usage-type: USAGE_SMS,
        start-time: block-height,
        end-time: none,
        duration: u1,
        data-amount: u0,
        destination: (some destination),
        network-type: network-type,
        qos-level: QOS_BASIC,
        cost-per-unit: cost,
        total-cost: cost,
        billing-timestamp: block-height,
        is-settled: false
      }
    )
    
    ;; Update subscriber balance and statistics
    (try! (update-subscriber-balance subscriber-id cost true))
    (update-usage-statistics subscriber-id USAGE_SMS u1 u0 cost)
    
    ;; Update counters
    (var-set next-usage-id (+ usage-id u1))
    (var-set total-usage-records (+ (var-get total-usage-records) u1))
    
    (ok usage-id)
  )
)

;; Top up prepaid balance
(define-public (top-up-balance (phone-number (string-ascii 20)) (amount uint))
  (let (
    (subscriber-lookup (unwrap! (map-get? phone-lookup { phone-number: phone-number }) ERR_SUBSCRIBER_NOT_FOUND))
    (subscriber-id (get subscriber-id subscriber-lookup))
  )
    ;; Transfer STX to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update balance
    (try! (update-subscriber-balance subscriber-id amount false))
    
    (ok amount)
  )
)

;; Read-only Functions

;; Get subscriber information
(define-read-only (get-subscriber (phone-number (string-ascii 20)))
  (match (map-get? phone-lookup { phone-number: phone-number })
    lookup (map-get? subscribers { subscriber-id: (get subscriber-id lookup) })
    none
  )
)

;; Get usage record
(define-read-only (get-usage-record (usage-id uint))
  (map-get? usage-records { usage-id: usage-id })
)

;; Get subscriber balance
(define-read-only (get-balance (phone-number (string-ascii 20)))
  (match (get-subscriber phone-number)
    subscriber (some (get balance subscriber))
    none
  )
)

;; Get usage statistics
(define-read-only (get-usage-stats (phone-number (string-ascii 20)) (period uint))
  (match (map-get? phone-lookup { phone-number: phone-number })
    lookup (map-get? usage-stats { subscriber-id: (get subscriber-id lookup), period: period })
    none
  )
)

;; Get operator information
(define-read-only (get-operator (operator-id uint))
  (map-get? operators { operator-id: operator-id })
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  {
    total-subscribers: (var-get total-subscribers),
    total-usage-records: (var-get total-usage-records),
    platform-fee-rate: (var-get platform-fee-rate),
    next-subscriber-id: (var-get next-subscriber-id)
  }
)

;; Administrative Functions

;; Register new operator
(define-public (register-operator
  (operator-name (string-ascii 64))
  (country-code (string-ascii 3))
  (network-prefix (string-ascii 5))
  (settlement-address principal)
)
  (let (
    (operator-id (var-get next-subscriber-id))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    
    (map-set operators
      { operator-id: operator-id }
      {
        operator-name: operator-name,
        country-code: country-code,
        network-prefix: network-prefix,
        is-authorized: true,
        settlement-address: settlement-address,
        total-subscribers: u0,
        total-revenue: u0,
        registration-date: block-height
      }
    )
    
    (ok operator-id)
  )
)

;; Set platform fee rate
(define-public (set-platform-fee-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (asserts! (<= new-rate u5) ERR_INVALID_USAGE_TYPE) ;; Max 5% fee
    (var-set platform-fee-rate new-rate)
    (ok new-rate)
  )
)

;; Deauthorize operator
(define-public (deauthorize-operator (operator-id uint))
  (let (
    (operator (unwrap! (map-get? operators { operator-id: operator-id }) ERR_NOT_AUTHORIZED))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (map-set operators
      { operator-id: operator-id }
      (merge operator { is-authorized: false })
    )
    (ok true)
  )
)

