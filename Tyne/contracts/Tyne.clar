;; Tyne - Lightweight Cross-Chain Synchronization Contract
;; A focused subsidiary contract for rapid sync operations and validation
;; Designed to work alongside BlockSync for specialized tasks

;; Contract Owner
(define-constant CONTRACT-OWNER tx-sender)

;; Error Constants
(define-constant ERR-NOT-AUTHORIZED (err u300))
(define-constant ERR-INVALID-SYNC-ID (err u301))
(define-constant ERR-SYNC-NOT-FOUND (err u302))
(define-constant ERR-ALREADY-PROCESSED (err u303))
(define-constant ERR-INVALID-SIGNATURE (err u304))
(define-constant ERR-EXPIRED-REQUEST (err u305))
(define-constant ERR-INSUFFICIENT-VALIDATORS (err u306))
(define-constant ERR-CONTRACT-PAUSED (err u307))
(define-constant ERR-INVALID-BLOCKCHAIN (err u308))
(define-constant ERR-DATA-HASH-MISMATCH (err u309))
(define-constant ERR-RATE-LIMIT-EXCEEDED (err u310))

;; Status Constants
(define-constant STATUS-PENDING u0)
(define-constant STATUS-VALIDATED u1)
(define-constant STATUS-SYNCED u2)
(define-constant STATUS-FAILED u3)
(define-constant STATUS-EXPIRED u4)

;; Configuration Constants
(define-constant MAX-SYNC-OPERATIONS u100)
(define-constant VALIDATION-TIMEOUT u500)
(define-constant MIN-VALIDATORS-REQUIRED u3)
(define-constant RATE-LIMIT-PERIOD u50)
(define-constant MAX-REQUESTS-PER-PERIOD u20)

;; Data Structures

;; Lightweight Sync Operations
(define-map SyncOperations
  { sync-id: (buff 32) }
  {
    source-blockchain: uint,
    target-blockchain: uint,
    data-hash: (buff 32),
    operation-type: (string-ascii 16),
    requester: principal,
    created-at: uint,
    expires-at: uint,
    status: uint,
    validator-count: uint,
    validation-threshold: uint
  }
)

;; Validator Registry
(define-map TyneValidators
  { validator: principal }
  {
    is-active: bool,
    reputation: uint,
    total-validations: uint,
    successful-validations: uint,
    registered-at: uint,
    last-activity: uint
  }
)

;; Validation Results
(define-map ValidationResults
  { sync-id: (buff 32), validator: principal }
  {
    result: bool,
    validated-at: uint,
    signature: (buff 65),
    gas-used: uint
  }
)

;; Quick Data Cache
(define-map DataCache
  { cache-key: (buff 32) }
  {
    data-value: (buff 128),
    blockchain-id: uint,
    cached-at: uint,
    access-count: uint,
    last-accessed: uint
  }
)

;; Rate Limiting
(define-map UserRateLimits
  { user: principal, period-start: uint }
  {
    request-count: uint,
    last-request: uint
  }
)

;; State Variables
(define-data-var contract-paused bool false)
(define-data-var next-operation-id uint u1)
(define-data-var total-operations uint u0)
(define-data-var successful-operations uint u0)
(define-data-var validator-count uint u0)

;; Read-only Functions

;; Get sync operation details
(define-read-only (get-sync-operation (sync-id (buff 32)))
  (map-get? SyncOperations { sync-id: sync-id })
)

;; Get validator information
(define-read-only (get-validator-info (validator principal))
  (map-get? TyneValidators { validator: validator })
)

;; Get validation result
(define-read-only (get-validation-result (sync-id (buff 32)) (validator principal))
  (map-get? ValidationResults { sync-id: sync-id, validator: validator })
)

;; Get cached data
(define-read-only (get-cache-entry (cache-key (buff 32)))
  (map-get? DataCache { cache-key: cache-key })
)

;; Check if validator is authorized
(define-read-only (is-authorized-validator (validator principal))
  (match (get-validator-info validator)
    validator-data (get is-active validator-data)
    false
  )
)

;; Calculate validation consensus
(define-read-only (has-consensus (sync-id (buff 32)))
  (match (get-sync-operation sync-id)
    operation-data
      (let
        (
          (threshold (get validation-threshold operation-data))
          (current-validations (get validator-count operation-data))
        )
        (>= current-validations threshold)
      )
    false
  )
)

;; Check rate limit for user
(define-read-only (check-rate-limit (user principal))
  (let
    (
      (current-period (/ stacks-block-height RATE-LIMIT-PERIOD))
      (period-start (* current-period RATE-LIMIT-PERIOD))
    )
    (match (map-get? UserRateLimits { user: user, period-start: period-start })
      rate-data (< (get request-count rate-data) MAX-REQUESTS-PER-PERIOD)
      true
    )
  )
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-operations: (var-get total-operations),
    successful-operations: (var-get successful-operations),
    validator-count: (var-get validator-count),
    contract-paused: (var-get contract-paused),
    success-rate: (if (> (var-get total-operations) u0)
                    (/ (* (var-get successful-operations) u100) (var-get total-operations))
                    u0)
  }
)

;; Get operation status
(define-read-only (get-operation-status (sync-id (buff 32)))
  (match (get-sync-operation sync-id)
    operation-data (get status operation-data)
    u999
  )
)

;; Public Functions

;; Register a new validator
(define-public (register-validator (validator principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    
    (map-set TyneValidators
      { validator: validator }
      {
        is-active: true,
        reputation: u100,
        total-validations: u0,
        successful-validations: u0,
        registered-at: stacks-block-height,
        last-activity: stacks-block-height
      }
    )
    
    (var-set validator-count (+ (var-get validator-count) u1))
    (ok validator)
  )
)

;; Create a new sync operation
(define-public (create-sync-operation 
  (sync-id (buff 32))
  (source-blockchain uint)
  (target-blockchain uint)
  (data-hash (buff 32))
  (operation-type (string-ascii 16)))
  (let
    (
      (expires-at (+ stacks-block-height VALIDATION-TIMEOUT))
      (threshold (if (< MIN-VALIDATORS-REQUIRED (var-get validator-count))
                   MIN-VALIDATORS-REQUIRED
                   (var-get validator-count)))
    )
    (begin
      (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
      (asserts! (check-rate-limit tx-sender) ERR-RATE-LIMIT-EXCEEDED)
      (asserts! (is-none (get-sync-operation sync-id)) ERR-ALREADY-PROCESSED)
      (asserts! (> threshold u0) ERR-INSUFFICIENT-VALIDATORS)
      
      ;; Update rate limit
      (update-rate-limit tx-sender)
      
      ;; Create sync operation
      (map-set SyncOperations
        { sync-id: sync-id }
        {
          source-blockchain: source-blockchain,
          target-blockchain: target-blockchain,
          data-hash: data-hash,
          operation-type: operation-type,
          requester: tx-sender,
          created-at: stacks-block-height,
          expires-at: expires-at,
          status: STATUS-PENDING,
          validator-count: u0,
          validation-threshold: threshold
        }
      )
      
      (var-set total-operations (+ (var-get total-operations) u1))
      (ok sync-id)
    )
  )
)

;; Submit validation for a sync operation
(define-public (submit-validation 
  (sync-id (buff 32))
  (validation-result bool)
  (signature (buff 65)))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-authorized-validator tx-sender) ERR-NOT-AUTHORIZED)
    
    (match (get-sync-operation sync-id)
      operation-data
        (begin
          (asserts! (< stacks-block-height (get expires-at operation-data)) ERR-EXPIRED-REQUEST)
          (asserts! (is-eq (get status operation-data) STATUS-PENDING) ERR-ALREADY-PROCESSED)
          (asserts! (is-none (get-validation-result sync-id tx-sender)) ERR-ALREADY-PROCESSED)
          
          ;; Record validation
          (map-set ValidationResults
            { sync-id: sync-id, validator: tx-sender }
            {
              result: validation-result,
              validated-at: stacks-block-height,
              signature: signature,
              gas-used: u1000
            }
          )
          
          ;; Update operation validator count
          (let
            (
              (new-validator-count (+ (get validator-count operation-data) u1))
              (updated-operation (merge operation-data { validator-count: new-validator-count }))
            )
            (map-set SyncOperations { sync-id: sync-id } updated-operation)
            
            ;; Check if consensus reached
            (if (has-consensus sync-id)
              (begin
                (finalize-sync-operation sync-id)
                (ok true)
              )
              (ok false)
            )
          )
        )
      ERR-SYNC-NOT-FOUND
    )
  )
)

;; Store data in cache
(define-public (store-data-cache 
  (cache-key (buff 32))
  (data-value (buff 128))
  (blockchain-id uint))
  (begin
    (asserts! (is-authorized-validator tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    
    (map-set DataCache
      { cache-key: cache-key }
      {
        data-value: data-value,
        blockchain-id: blockchain-id,
        cached-at: stacks-block-height,
        access-count: u1,
        last-accessed: stacks-block-height
      }
    )
    
    (ok cache-key)
  )
)

;; Access cached data
(define-public (access-cache-data (cache-key (buff 32)))
  (match (get-cache-entry cache-key)
    cache-data
      (let
        (
          (new-access-count (+ (get access-count cache-data) u1))
          (updated-cache (merge cache-data {
            access-count: new-access-count,
            last-accessed: stacks-block-height
          }))
        )
        (map-set DataCache { cache-key: cache-key } updated-cache)
        (ok (get data-value cache-data))
      )
    (err u404)
  )
)

;; Private Helper Functions

;; Update user rate limit
(define-private (update-rate-limit (user principal))
  (let
    (
      (current-period (/ stacks-block-height RATE-LIMIT-PERIOD))
      (period-start (* current-period RATE-LIMIT-PERIOD))
    )
    (match (map-get? UserRateLimits { user: user, period-start: period-start })
      rate-data
        (map-set UserRateLimits
          { user: user, period-start: period-start }
          (merge rate-data {
            request-count: (+ (get request-count rate-data) u1),
            last-request: stacks-block-height
          })
        )
      (map-set UserRateLimits
        { user: user, period-start: period-start }
        {
          request-count: u1,
          last-request: stacks-block-height
        }
      )
    )
  )
)

;; Finalize sync operation
(define-private (finalize-sync-operation (sync-id (buff 32)))
  (match (get-sync-operation sync-id)
    operation-data
      (let
        (
          (updated-operation (merge operation-data { status: STATUS-SYNCED }))
        )
        (map-set SyncOperations { sync-id: sync-id } updated-operation)
        (var-set successful-operations (+ (var-get successful-operations) u1))
        true
      )
    false
  )
)

;; Update validator statistics
(define-private (update-validator-stats (validator principal) (success bool))
  (match (get-validator-info validator)
    validator-data
      (let
        (
          (new-total (+ (get total-validations validator-data) u1))
          (new-successful (+ (get successful-validations validator-data) (if success u1 u0)))
          (new-reputation (if (> new-total u0) (/ (* new-successful u100) new-total) u100))
        )
        (map-set TyneValidators
          { validator: validator }
          (merge validator-data {
            total-validations: new-total,
            successful-validations: new-successful,
            reputation: new-reputation,
            last-activity: stacks-block-height
          })
        )
      )
    false
  )
)

;; Administrative Functions

;; Pause contract
(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set contract-paused true)
    (ok true)
  )
)

;; Unpause contract
(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set contract-paused false)
    (ok true)
  )
)

;; Deactivate validator
(define-public (deactivate-validator (validator principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    
    (match (get-validator-info validator)
      validator-data
        (begin
          (map-set TyneValidators
            { validator: validator }
            (merge validator-data { is-active: false })
          )
          (var-set validator-count (- (var-get validator-count) u1))
          (ok validator)
        )
      ERR-NOT-AUTHORIZED
    )
  )
)

;; Clean expired operations
(define-public (clean-expired-operation (sync-id (buff 32)))
  (begin
    (asserts! (is-authorized-validator tx-sender) ERR-NOT-AUTHORIZED)
    
    (match (get-sync-operation sync-id)
      operation-data
        (begin
          (asserts! (>= stacks-block-height (get expires-at operation-data)) ERR-INVALID-SYNC-ID)
          (asserts! (is-eq (get status operation-data) STATUS-PENDING) ERR-ALREADY-PROCESSED)
          
          (map-set SyncOperations
            { sync-id: sync-id }
            (merge operation-data { status: STATUS-EXPIRED })
          )
          (ok sync-id)
        )
      ERR-SYNC-NOT-FOUND
    )
  )
)