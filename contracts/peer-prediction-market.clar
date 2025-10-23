;; Peer Prediction Market Contract
;; Enables peer-to-peer sports betting with oracle-verified outcomes

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-insufficient-funds (err u103))
(define-constant err-market-closed (err u104))
(define-constant err-market-not-resolved (err u105))
(define-constant err-already-claimed (err u106))
(define-constant err-invalid-outcome (err u107))
(define-constant err-market-expired (err u108))
(define-constant err-unauthorized (err u109))
(define-constant err-already-bet (err u110))
(define-constant err-market-active (err u111))

;; Market status constants
(define-constant status-open u1)
(define-constant status-closed u2)
(define-constant status-resolved u3)
(define-constant status-cancelled u4)

;; Data Variables
(define-data-var market-nonce uint u0)
(define-data-var platform-fee-percent uint u2) ;; 2% platform fee
(define-data-var total-liquidity uint u0)

;; Data Maps
(define-map markets
  { market-id: uint }
  {
    creator: principal,
    event-description: (string-ascii 256),
    outcome-options: uint,
    created-at: uint,
    expiry-block: uint,
    status: uint,
    total-pool: uint,
    winning-outcome: (optional uint),
    oracle: principal
  }
)

(define-map bets
  { market-id: uint, bettor: principal }
  {
    outcome-choice: uint,
    amount: uint,
    claimed: bool
  }
)

(define-map outcome-pools
  { market-id: uint, outcome: uint }
  { total-amount: uint, bettor-count: uint }
)

(define-map liquidity-providers
  { provider: principal, market-id: uint }
  { amount: uint, withdrawn: bool }
)

(define-map oracle-registry
  { oracle: principal }
  { active: bool, reputation: uint }
)

;; Private Functions
(define-private (calculate-fee (amount uint))
  (/ (* amount (var-get platform-fee-percent)) u100)
)

(define-private (calculate-payout (market-id uint) (bettor principal))
  (let
    (
      (bet-info (unwrap! (map-get? bets { market-id: market-id, bettor: bettor }) u0))
      (market-info (unwrap! (map-get? markets { market-id: market-id }) u0))
      (winning-outcome (unwrap! (get winning-outcome market-info) u0))
      (winning-pool (unwrap! (map-get? outcome-pools { market-id: market-id, outcome: winning-outcome }) u0))
      (total-pool (get total-pool market-info))
      (bet-amount (get amount bet-info))
      (winning-total (get total-amount winning-pool))
    )
    (if (is-eq (get outcome-choice bet-info) winning-outcome)
      (/ (* bet-amount total-pool) winning-total)
      u0
    )
  )
)

;; Read-only Functions
(define-read-only (get-market (market-id uint))
  (map-get? markets { market-id: market-id })
)

(define-read-only (get-bet (market-id uint) (bettor principal))
  (map-get? bets { market-id: market-id, bettor: bettor })
)

(define-read-only (get-outcome-pool (market-id uint) (outcome uint))
  (map-get? outcome-pools { market-id: market-id, outcome: outcome })
)

(define-read-only (get-market-nonce)
  (ok (var-get market-nonce))
)

(define-read-only (get-platform-fee)
  (ok (var-get platform-fee-percent))
)

(define-read-only (get-total-liquidity)
  (ok (var-get total-liquidity))
)

(define-read-only (is-oracle-active (oracle principal))
  (match (map-get? oracle-registry { oracle: oracle })
    registry-info (ok (get active registry-info))
    (ok false)
  )
)

(define-read-only (calculate-potential-payout (market-id uint) (outcome uint) (bet-amount uint))
  (let
    (
      (market-info (unwrap! (map-get? markets { market-id: market-id }) err-not-found))
      (outcome-pool (default-to { total-amount: u0, bettor-count: u0 } 
        (map-get? outcome-pools { market-id: market-id, outcome: outcome })))
      (total-pool (get total-pool market-info))
      (outcome-total (get total-amount outcome-pool))
      (new-total-pool (+ total-pool bet-amount))
      (new-outcome-total (+ outcome-total bet-amount))
    )
    (ok (/ (* bet-amount new-total-pool) new-outcome-total))
  )
)

;; Public Functions
(define-public (register-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set oracle-registry
      { oracle: oracle }
      { active: true, reputation: u100 }
    ))
  )
)

(define-public (deactivate-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set oracle-registry
      { oracle: oracle }
      { active: false, reputation: u0 }
    ))
  )
)

(define-public (create-market 
  (event-description (string-ascii 256))
  (outcome-options uint)
  (expiry-block uint)
  (oracle principal))
  (let
    (
      (market-id (var-get market-nonce))
      (oracle-info (unwrap! (map-get? oracle-registry { oracle: oracle }) err-unauthorized))
    )
    (asserts! (get active oracle-info) err-unauthorized)
    (asserts! (> outcome-options u1) err-invalid-outcome)
    (asserts! (> expiry-block stacks-block-height) err-market-expired)
    
    (map-set markets
      { market-id: market-id }
      {
        creator: tx-sender,
        event-description: event-description,
        outcome-options: outcome-options,
        created-at: stacks-block-height,
        expiry-block: expiry-block,
        status: status-open,
        total-pool: u0,
        winning-outcome: none,
        oracle: oracle
      }
    )
    
    (var-set market-nonce (+ market-id u1))
    (ok market-id)
  )
)

(define-public (place-bet (market-id uint) (outcome uint) (amount uint))
  (let
    (
      (market-info (unwrap! (map-get? markets { market-id: market-id }) err-not-found))
      (existing-bet (map-get? bets { market-id: market-id, bettor: tx-sender }))
      (current-pool (default-to { total-amount: u0, bettor-count: u0 } 
        (map-get? outcome-pools { market-id: market-id, outcome: outcome })))
    )
    (asserts! (is-none existing-bet) err-already-bet)
    (asserts! (is-eq (get status market-info) status-open) err-market-closed)
    (asserts! (< stacks-block-height (get expiry-block market-info)) err-market-expired)
    (asserts! (< outcome (get outcome-options market-info)) err-invalid-outcome)
    (asserts! (> amount u0) err-insufficient-funds)
    
    ;; Transfer STX from bettor to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Record bet
    (map-set bets
      { market-id: market-id, bettor: tx-sender }
      {
        outcome-choice: outcome,
        amount: amount,
        claimed: false
      }
    )
    
    ;; Update outcome pool
    (map-set outcome-pools
      { market-id: market-id, outcome: outcome }
      {
        total-amount: (+ (get total-amount current-pool) amount),
        bettor-count: (+ (get bettor-count current-pool) u1)
      }
    )
    
    ;; Update market total pool
    (map-set markets
      { market-id: market-id }
      (merge market-info { total-pool: (+ (get total-pool market-info) amount) })
    )
    
    (ok true)
  )
)

(define-public (close-market (market-id uint))
  (let
    (
      (market-info (unwrap! (map-get? markets { market-id: market-id }) err-not-found))
    )
    (asserts! (or 
      (is-eq tx-sender (get creator market-info))
      (is-eq tx-sender contract-owner)
      (>= stacks-block-height (get expiry-block market-info))
    ) err-unauthorized)
    (asserts! (is-eq (get status market-info) status-open) err-market-closed)
    
    (ok (map-set markets
      { market-id: market-id }
      (merge market-info { status: status-closed })
    ))
  )
)

(define-public (resolve-market (market-id uint) (winning-outcome uint))
  (let
    (
      (market-info (unwrap! (map-get? markets { market-id: market-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get oracle market-info)) err-unauthorized)
    (asserts! (is-eq (get status market-info) status-closed) err-market-active)
    (asserts! (< winning-outcome (get outcome-options market-info)) err-invalid-outcome)
    
    (ok (map-set markets
      { market-id: market-id }
      (merge market-info { 
        status: status-resolved,
        winning-outcome: (some winning-outcome)
      })
    ))
  )
)

(define-public (claim-winnings (market-id uint))
  (let
    (
      (bettor tx-sender)
      (market-info (unwrap! (map-get? markets { market-id: market-id }) err-not-found))
      (bet-info (unwrap! (map-get? bets { market-id: market-id, bettor: bettor }) err-not-found))
      (winning-outcome (unwrap! (get winning-outcome market-info) err-market-not-resolved))
      (payout (calculate-payout market-id bettor))
      (fee (calculate-fee payout))
      (net-payout (- payout fee))
    )
    (asserts! (is-eq (get status market-info) status-resolved) err-market-not-resolved)
    (asserts! (not (get claimed bet-info)) err-already-claimed)
    (asserts! (is-eq (get outcome-choice bet-info) winning-outcome) err-invalid-outcome)
    (asserts! (> payout u0) err-insufficient-funds)
    
    ;; Mark as claimed
    (map-set bets
      { market-id: market-id, bettor: bettor }
      (merge bet-info { claimed: true })
    )
    
    ;; Transfer winnings to bettor
    (try! (as-contract (stx-transfer? net-payout tx-sender bettor)))
    
    (ok net-payout)
  )
)

(define-public (provide-liquidity (market-id uint) (amount uint))
  (let
    (
      (market-info (unwrap! (map-get? markets { market-id: market-id }) err-not-found))
      (existing-provision (map-get? liquidity-providers { provider: tx-sender, market-id: market-id }))
    )
    (asserts! (is-eq (get status market-info) status-open) err-market-closed)
    (asserts! (> amount u0) err-insufficient-funds)
    (asserts! (is-none existing-provision) err-already-exists)
    
    ;; Transfer STX from provider to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Record liquidity provision
    (map-set liquidity-providers
      { provider: tx-sender, market-id: market-id }
      { amount: amount, withdrawn: false }
    )
    
    (var-set total-liquidity (+ (var-get total-liquidity) amount))
    
    (ok true)
  )
)

(define-public (withdraw-liquidity (market-id uint))
  (let
    (
      (provider tx-sender)
      (market-info (unwrap! (map-get? markets { market-id: market-id }) err-not-found))
      (provision (unwrap! (map-get? liquidity-providers { provider: provider, market-id: market-id }) err-not-found))
      (amount (get amount provision))
    )
    (asserts! (or 
      (is-eq (get status market-info) status-resolved)
      (is-eq (get status market-info) status-cancelled)
    ) err-market-active)
    (asserts! (not (get withdrawn provision)) err-already-claimed)
    
    ;; Mark as withdrawn
    (map-set liquidity-providers
      { provider: provider, market-id: market-id }
      (merge provision { withdrawn: true })
    )
    
    ;; Return liquidity to provider
    (try! (as-contract (stx-transfer? amount tx-sender provider)))
    
    (var-set total-liquidity (- (var-get total-liquidity) amount))
    
    (ok amount)
  )
)

(define-public (cancel-market (market-id uint))
  (let
    (
      (market-info (unwrap! (map-get? markets { market-id: market-id }) err-not-found))
    )
    (asserts! (or 
      (is-eq tx-sender (get creator market-info))
      (is-eq tx-sender contract-owner)
    ) err-unauthorized)
    (asserts! (is-eq (get status market-info) status-open) err-market-closed)
    
    (ok (map-set markets
      { market-id: market-id }
      (merge market-info { status: status-cancelled })
    ))
  )
)

(define-public (update-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u10) err-invalid-outcome) ;; Max 10% fee
    (ok (var-set platform-fee-percent new-fee))
  )
)


