;; AffectEngine
;; A synthetic asset contract for emotion-AI sector exposure.
;; Users can mint synthetic AFFECT tokens backed by STX collateral,
;; track a hypothetical emotion-AI sector index, manage positions,
;; and earn yield on collateral holdings.

;; ---------------------------------------------------------------
;; Constants
;; ---------------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER             (err u100))
(define-constant ERR-PAUSED                (err u101))
(define-constant ERR-ZERO-AMOUNT           (err u102))
(define-constant ERR-INSUFFICIENT-BALANCE  (err u103))
(define-constant ERR-BELOW-MIN-COLLATERAL  (err u104))
(define-constant ERR-POSITION-NOT-FOUND    (err u105))
(define-constant ERR-ALREADY-INITIALIZED   (err u106))
(define-constant ERR-ORACLE-STALE          (err u107))
(define-constant ERR-UNDERCOLLATERALIZED   (err u108))
(define-constant ERR-COOLDOWN-ACTIVE       (err u109))
(define-constant ERR-EXCEEDS-CAP           (err u110))
(define-constant ERR-INVALID-RATIO         (err u111))
(define-constant ERR-NOT-LIQUIDATABLE      (err u112))
(define-constant ERR-SELF-LIQUIDATION      (err u113))
(define-constant ERR-TRANSFER-FAILED       (err u114))

;; Collateral ratio basis points (150% = 15000 bps)
(define-constant MIN-COLLATERAL-RATIO u15000)
;; Liquidation threshold basis points (120% = 12000 bps)
(define-constant LIQUIDATION-THRESHOLD    u12000)
;; Liquidation penalty paid to liquidator (10% = 1000 bps)
(define-constant LIQUIDATION-BONUS        u1000)
;; Protocol fee on mint/burn in bps (0.5% = 50 bps)
(define-constant PROTOCOL-FEE-BPS         u50)
;; Yield rate per block in bps (annualised ~5%, ~0.000015% per block)
(define-constant YIELD-RATE-PER-BLOCK     u1)
;; Maximum oracle staleness in blocks (~1 hour at 10s/block)
(define-constant MAX-ORACLE-STALENESS     u360)
;; Minimum deposit in micro-STX (1 STX)
(define-constant MIN-DEPOSIT              u1000000)
;; Global supply cap for synthetic AFFECT tokens (100 million)
(define-constant GLOBAL-SUPPLY-CAP        u100000000000000)
;; Cooldown blocks between actions per user (6 blocks ~ 1 min)
(define-constant ACTION-COOLDOWN-BLOCKS   u6)
;; Basis points denominator
(define-constant BPS-DENOM                u10000)

;; ---------------------------------------------------------------
;; Data Variables
;; ---------------------------------------------------------------

;; Whether the contract has been paused by the owner
(define-data-var is-paused bool false)

;; Whether the contract has been initialized
(define-data-var is-initialized bool false)

;; Total synthetic AFFECT tokens in circulation
(define-data-var total-supply uint u0)

;; Total STX collateral locked in the contract
(define-data-var total-collateral uint u0)

;; Accumulated protocol fees (in micro-STX)
(define-data-var protocol-fees-accumulated uint u0)

;; Current emotion-AI sector index price (in micro-STX per AFFECT unit, 6 decimals)
;; Default bootstrap price: 1 AFFECT = 1 STX = 1000000 micro-STX
(define-data-var index-price uint u1000000)

;; Block at which the oracle price was last updated
(define-data-var oracle-last-updated uint u0)

;; Address of the designated oracle updater
(define-data-var oracle-updater principal CONTRACT-OWNER)

;; Treasury address for protocol fees
(define-data-var treasury principal CONTRACT-OWNER)

;; ---------------------------------------------------------------
;; Data Maps
;; ---------------------------------------------------------------

;; AFFECT token balances per principal
(define-map balances principal uint)

;; Allowances: owner -> spender -> amount
(define-map allowances { owner: principal, spender: principal } uint)

;; Collateral positions: tracks each user's locked STX and minted AFFECT
(define-map positions
  principal
  {
    collateral: uint,      ;; micro-STX deposited
    minted:     uint,      ;; AFFECT tokens minted
    last-yield-block: uint ;; block at which yield was last accrued
  }
)

;; Accrued but unclaimed yield per user (in micro-STX)
(define-map pending-yield principal uint)

;; Last action block per user (for cooldown enforcement)
(define-map last-action-block principal uint)

;; ---------------------------------------------------------------
;; Private Helpers
;; ---------------------------------------------------------------

;; Assert contract is not paused
(define-private (assert-not-paused)
  (if (var-get is-paused) ERR-PAUSED (ok true))
)

;; Assert caller is contract owner
(define-private (assert-owner)
  (if (is-eq tx-sender CONTRACT-OWNER) (ok true) ERR-NOT-OWNER)
)

;; Get balance of a principal (defaults to 0)
(define-private (get-balance-of (who principal))
  (default-to u0 (map-get? balances who))
)

;; Get allowance
(define-private (get-allowance-of (owner principal) (spender principal))
  (default-to u0 (map-get? allowances { owner: owner, spender: spender }))
)

;; Compute collateral ratio in bps for given collateral and minted amounts
;; collateral-ratio = (collateral / (minted * price)) * 10000
;; Returns u999999 when minted is zero (effectively infinite collateral ratio)
(define-private (compute-collateral-ratio (collateral uint) (minted uint) (price uint))
  (if (or (is-eq minted u0) (is-eq price u0))
    u999999
    (/ (* collateral BPS-DENOM) (/ (* minted price) u1000000))
  )
)

;; Calculate protocol fee amount from a gross amount
(define-private (calc-fee (amount uint))
  (/ (* amount PROTOCOL-FEE-BPS) BPS-DENOM)
)

;; Compute blocks elapsed since last yield accrual
(define-private (blocks-since (last-block uint))
  (if (>= stacks-block-height last-block)
    (- stacks-block-height last-block)
    u0
  )
)

;; Compute pending yield for a position (in micro-STX)
;; yield = collateral * rate-per-block * blocks-elapsed / 10000
(define-private (compute-yield (collateral uint) (last-block uint))
  (let ((elapsed (blocks-since last-block)))
    (/ (* collateral (* YIELD-RATE-PER-BLOCK elapsed)) BPS-DENOM)
  )
)

;; Enforce per-user action cooldown
(define-private (assert-cooldown (who principal))
  (let ((last (default-to u0 (map-get? last-action-block who))))
    (if (>= (blocks-since last) ACTION-COOLDOWN-BLOCKS)
      (ok true)
      ERR-COOLDOWN-ACTIVE
    )
  )
)

;; Record current block as last action for user
(define-private (record-action (who principal))
  (map-set last-action-block who stacks-block-height)
)

;; Mint AFFECT tokens to a recipient (internal)
(define-private (mint-tokens (to principal) (amount uint))
  (let ((current (get-balance-of to))
        (supply  (var-get total-supply)))
    (asserts! (<= (+ supply amount) GLOBAL-SUPPLY-CAP) ERR-EXCEEDS-CAP)
    (map-set balances to (+ current amount))
    (var-set total-supply (+ supply amount))
    (ok true)
  )
)

;; Burn AFFECT tokens from a principal (internal)
(define-private (burn-tokens (from principal) (amount uint))
  (let ((current (get-balance-of from)))
    (asserts! (>= current amount) ERR-INSUFFICIENT-BALANCE)
    (map-set balances from (- current amount))
    (var-set total-supply (- (var-get total-supply) amount))
    (ok true)
  )
)

;; Accrue yield to a position, storing it in pending-yield.
;; Returns true when a position was found and updated, false otherwise.
;; Does NOT return a Response so that call sites avoid the indeterminate
;; error-type problem that arises when try! is used on a function that
;; only ever produces (ok ...) with no reachable (err ...) branch.
(define-private (accrue-yield (who principal))
  (match (map-get? positions who)
    pos
      (let (
        (yield-amount (compute-yield (get collateral pos) (get last-yield-block pos)))
        (existing     (default-to u0 (map-get? pending-yield who)))
      )
        (map-set pending-yield who (+ existing yield-amount))
        (map-set positions who (merge pos { last-yield-block: stacks-block-height }))
      )
    false
  )
)

;; ---------------------------------------------------------------
;; Read-Only Functions
;; ---------------------------------------------------------------

;; Return AFFECT token balance of a principal
(define-read-only (get-balance (who principal))
  (ok (get-balance-of who))
)

;; Return total AFFECT supply
(define-read-only (get-total-supply)
  (ok (var-get total-supply))
)

;; Return current index price (micro-STX per AFFECT)
(define-read-only (get-index-price)
  (ok (var-get index-price))
)

;; Return a user's collateral position
(define-read-only (get-position (who principal))
  (ok (map-get? positions who))
)

;; Return pending yield for a user (includes un-accrued yield estimate)
(define-read-only (get-pending-yield (who principal))
  (let (
    (stored (default-to u0 (map-get? pending-yield who)))
    (pos    (map-get? positions who))
  )
    (match pos
      p
        (ok (+ stored (compute-yield (get collateral p) (get last-yield-block p))))
      (ok stored)
    )
  )
)

;; Return the current collateral ratio (in bps) for a user
(define-read-only (get-collateral-ratio (who principal))
  (match (map-get? positions who)
    pos
      (ok (compute-collateral-ratio
            (get collateral pos)
            (get minted pos)
            (var-get index-price)))
    (ok u0)
  )
)

;; Return whether oracle price is stale
(define-read-only (is-oracle-stale)
  (ok (> (blocks-since (var-get oracle-last-updated)) MAX-ORACLE-STALENESS))
)

;; Return total STX collateral in contract
(define-read-only (get-total-collateral)
  (ok (var-get total-collateral))
)

;; Return allowance for spender on behalf of owner
(define-read-only (get-allowance (owner principal) (spender principal))
  (ok (get-allowance-of owner spender))
)

;; Return whether a position is liquidatable
(define-read-only (is-liquidatable (who principal))
  (match (map-get? positions who)
    pos
      (let ((ratio (compute-collateral-ratio
                      (get collateral pos)
                      (get minted pos)
                      (var-get index-price))))
        (ok (< ratio LIQUIDATION-THRESHOLD))
      )
    (ok false)
  )
)

;; Return contract-level summary stats
(define-read-only (get-stats)
  (ok {
    total-supply:     (var-get total-supply),
    total-collateral: (var-get total-collateral),
    index-price:      (var-get index-price),
    protocol-fees:    (var-get protocol-fees-accumulated),
    is-paused:        (var-get is-paused)
  })
)

;; ---------------------------------------------------------------
;; Initialization
;; ---------------------------------------------------------------

;; Initialize the contract with a bootstrap price.
;; Can only be called once by the owner.
(define-public (initialize (bootstrap-price uint) (oracle principal) (treasury-addr principal))
  (begin
    (try! (assert-owner))
    (asserts! (not (var-get is-initialized)) ERR-ALREADY-INITIALIZED)
    (asserts! (> bootstrap-price u0) ERR-ZERO-AMOUNT)
    (var-set index-price bootstrap-price)
    (var-set oracle-last-updated stacks-block-height)
    (var-set oracle-updater oracle)
    (var-set treasury treasury-addr)
    (var-set is-initialized true)
    (ok true)
  )
)

;; ---------------------------------------------------------------
;; Oracle
;; ---------------------------------------------------------------

;; Update the emotion-AI sector index price.
;; Only the designated oracle updater may call this.
(define-public (update-price (new-price uint))
  (begin
    (asserts! (is-eq tx-sender (var-get oracle-updater)) ERR-NOT-OWNER)
    (try! (assert-not-paused))
    (asserts! (> new-price u0) ERR-ZERO-AMOUNT)
    (var-set index-price new-price)
    (var-set oracle-last-updated stacks-block-height)
    (ok new-price)
  )
)

;; Transfer oracle-updater role
(define-public (set-oracle-updater (new-oracle principal))
  (begin
    (try! (assert-owner))
    (var-set oracle-updater new-oracle)
    (ok true)
  )
)

;; ---------------------------------------------------------------
;; SIP-010-like Token Functions
;; ---------------------------------------------------------------

;; Transfer AFFECT tokens between principals
(define-public (transfer (amount uint) (from principal) (to principal) (memo (optional (buff 34))))
  (begin
    (try! (assert-not-paused))
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (is-eq tx-sender from) ERR-NOT-OWNER)
    (let ((from-balance (get-balance-of from)))
      (asserts! (>= from-balance amount) ERR-INSUFFICIENT-BALANCE)
      (map-set balances from (- from-balance amount))
      (map-set balances to   (+ (get-balance-of to) amount))
      (match memo m (begin (print m) true) true)
      (ok true)
    )
  )
)

;; Transfer AFFECT tokens on behalf of another principal (requires prior approval)
(define-public (transfer-from (amount uint) (from principal) (to principal))
  (begin
    (try! (assert-not-paused))
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (let (
      (allowed      (get-allowance-of from tx-sender))
      (from-balance (get-balance-of from))
    )
      (asserts! (>= allowed amount) ERR-INSUFFICIENT-BALANCE)
      (asserts! (>= from-balance amount) ERR-INSUFFICIENT-BALANCE)
      (map-set allowances { owner: from, spender: tx-sender } (- allowed amount))
      (map-set balances from (- from-balance amount))
      (map-set balances to   (+ (get-balance-of to) amount))
      (ok true)
    )
  )
)

;; Approve a spender to transfer up to amount on caller's behalf
(define-public (approve (spender principal) (amount uint))
  (begin
    (try! (assert-not-paused))
    (map-set allowances { owner: tx-sender, spender: spender } amount)
    (ok true)
  )
)

;; ---------------------------------------------------------------
;; Collateral and Minting
;; ---------------------------------------------------------------

;; Deposit STX as collateral and mint AFFECT tokens.
;; The caller specifies how many AFFECT tokens to mint; the contract
;; validates that the deposit satisfies the minimum collateral ratio.
(define-public (deposit-and-mint (stx-amount uint) (mint-amount uint))
  (begin
    (try! (assert-not-paused))
    (try! (assert-cooldown tx-sender))
    (asserts! (>= stx-amount MIN-DEPOSIT) ERR-ZERO-AMOUNT)
    (asserts! (> mint-amount u0) ERR-ZERO-AMOUNT)
    ;; Oracle must be fresh
    (asserts! (not (unwrap-panic (is-oracle-stale))) ERR-ORACLE-STALE)
    (let (
      (price          (var-get index-price))
      (existing       (default-to
                        { collateral: u0, minted: u0, last-yield-block: stacks-block-height }
                        (map-get? positions tx-sender)))
      (new-collateral (+ (get collateral existing) stx-amount))
      (new-minted     (+ (get minted existing) mint-amount))
      (ratio          (compute-collateral-ratio new-collateral new-minted price))
      (fee            (calc-fee stx-amount))
      (net-collateral (- stx-amount fee))
    )
      (asserts! (>= ratio MIN-COLLATERAL-RATIO) ERR-BELOW-MIN-COLLATERAL)
      ;; Accrue any outstanding yield before modifying position
      (accrue-yield tx-sender)
      ;; Transfer STX collateral from caller to this contract
      (try! (stx-transfer? stx-amount tx-sender (as-contract tx-sender)))
      ;; Record protocol fee
      (var-set protocol-fees-accumulated (+ (var-get protocol-fees-accumulated) fee))
      ;; Update position
      (map-set positions tx-sender {
        collateral:       (+ (get collateral existing) net-collateral),
        minted:           new-minted,
        last-yield-block: stacks-block-height
      })
      ;; Update totals
      (var-set total-collateral (+ (var-get total-collateral) net-collateral))
      ;; Mint AFFECT tokens to caller
      (try! (mint-tokens tx-sender mint-amount))
      ;; Record action for cooldown
      (record-action tx-sender)
      (ok { minted: mint-amount, collateral-locked: net-collateral, ratio: ratio })
    )
  )
)

;; Add additional collateral to an existing position (no new minting)
(define-public (add-collateral (stx-amount uint))
  (begin
    (try! (assert-not-paused))
    (try! (assert-cooldown tx-sender))
    (asserts! (>= stx-amount MIN-DEPOSIT) ERR-ZERO-AMOUNT)
    (asserts! (is-some (map-get? positions tx-sender)) ERR-POSITION-NOT-FOUND)
    (let (
      (pos (unwrap-panic (map-get? positions tx-sender)))
      (fee (calc-fee stx-amount))
      (net (- stx-amount fee))
    )
      (accrue-yield tx-sender)
      (try! (stx-transfer? stx-amount tx-sender (as-contract tx-sender)))
      (var-set protocol-fees-accumulated (+ (var-get protocol-fees-accumulated) fee))
      (map-set positions tx-sender (merge pos {
        collateral:       (+ (get collateral pos) net),
        last-yield-block: stacks-block-height
      }))
      (var-set total-collateral (+ (var-get total-collateral) net))
      (record-action tx-sender)
      (ok net)
    )
  )
)

;; Burn AFFECT tokens and unlock proportional collateral.
;; burn-amount: number of AFFECT tokens to burn.
(define-public (burn-and-withdraw (burn-amount uint))
  (begin
    (try! (assert-not-paused))
    (try! (assert-cooldown tx-sender))
    (asserts! (> burn-amount u0) ERR-ZERO-AMOUNT)
    (asserts! (is-some (map-get? positions tx-sender)) ERR-POSITION-NOT-FOUND)
    (let (
      (pos        (unwrap-panic (map-get? positions tx-sender)))
      (price      (var-get index-price))
      (minted     (get minted pos))
      (collateral (get collateral pos))
    )
      (asserts! (>= minted burn-amount) ERR-INSUFFICIENT-BALANCE)
      ;; Collateral to release is proportional to share of minted tokens being burned
      (let (
        (release-collateral   (/ (* collateral burn-amount) minted))
        (remaining-minted     (- minted burn-amount))
        (remaining-collateral (- collateral release-collateral))
        (new-ratio            (compute-collateral-ratio remaining-collateral remaining-minted price))
        (fee                  (calc-fee release-collateral))
        (net-out              (- release-collateral fee))
      )
        (asserts!
          (or (is-eq remaining-minted u0) (>= new-ratio MIN-COLLATERAL-RATIO))
          ERR-UNDERCOLLATERALIZED)
        ;; Accrue yield before changing position
        (accrue-yield tx-sender)
        ;; Burn AFFECT from caller
        (try! (burn-tokens tx-sender burn-amount))
        ;; Update position
        (map-set positions tx-sender (merge pos {
          collateral:       remaining-collateral,
          minted:           remaining-minted,
          last-yield-block: stacks-block-height
        }))
        ;; Update totals
        (var-set total-collateral (- (var-get total-collateral) release-collateral))
        (var-set protocol-fees-accumulated (+ (var-get protocol-fees-accumulated) fee))
        ;; Return net collateral to caller
        (try! (as-contract (stx-transfer? net-out tx-sender tx-sender)))
        (record-action tx-sender)
        (ok { burned: burn-amount, released: net-out, new-ratio: new-ratio })
      )
    )
  )
)

;; Claim accrued STX yield from a collateral position
(define-public (claim-yield)
  (begin
    (try! (assert-not-paused))
    (asserts! (is-some (map-get? positions tx-sender)) ERR-POSITION-NOT-FOUND)
    ;; Accrue latest yield
    (accrue-yield tx-sender)
    (let (
      (yield-amount (default-to u0 (map-get? pending-yield tx-sender)))
      (contract-bal (stx-get-balance (as-contract tx-sender)))
    )
      (asserts! (> yield-amount u0) ERR-ZERO-AMOUNT)
      ;; Only pay out what the contract can afford
      (let ((payout (if (>= contract-bal yield-amount) yield-amount contract-bal)))
        (map-set pending-yield tx-sender u0)
        (try! (as-contract (stx-transfer? payout tx-sender tx-sender)))
        (record-action tx-sender)
        (ok payout)
      )
    )
  )
)

;; ---------------------------------------------------------------
;; Liquidation
;; ---------------------------------------------------------------

;; Liquidate an undercollateralized position.
;; The liquidator must hold enough AFFECT tokens to cover the full debt.
;; They receive the seized collateral plus a liquidation bonus.
(define-public (liquidate (target principal))
  (begin
    (try! (assert-not-paused))
    (asserts! (not (is-eq tx-sender target)) ERR-SELF-LIQUIDATION)
    (asserts! (is-some (map-get? positions target)) ERR-POSITION-NOT-FOUND)
    (asserts! (not (unwrap-panic (is-oracle-stale))) ERR-ORACLE-STALE)
    (let (
      (pos   (unwrap-panic (map-get? positions target)))
      (price (var-get index-price))
      (ratio (compute-collateral-ratio (get collateral pos) (get minted pos) price))
    )
      (asserts! (< ratio LIQUIDATION-THRESHOLD) ERR-NOT-LIQUIDATABLE)
      (let (
        (minted       (get minted pos))
        (collateral   (get collateral pos))
        (bonus        (/ (* collateral LIQUIDATION-BONUS) BPS-DENOM))
        (payout       (+ collateral bonus))
        (contract-bal (stx-get-balance (as-contract tx-sender)))
        (actual-payout (if (>= contract-bal payout) payout contract-bal))
      )
        ;; Liquidator must hold enough AFFECT to cover the target's debt
        (asserts! (>= (get-balance-of tx-sender) minted) ERR-INSUFFICIENT-BALANCE)
        ;; Accrue yield for target before wiping position
        (accrue-yield target)
        ;; Burn AFFECT tokens from liquidator to cover debt
        (try! (burn-tokens tx-sender minted))
        ;; Wipe the target's position
        (map-set positions target {
          collateral:       u0,
          minted:           u0,
          last-yield-block: stacks-block-height
        })
        (var-set total-collateral
          (if (>= (var-get total-collateral) collateral)
            (- (var-get total-collateral) collateral)
            u0
          )
        )
        ;; Pay out seized collateral + bonus to liquidator
        (try! (as-contract (stx-transfer? actual-payout tx-sender tx-sender)))
        (record-action tx-sender)
        (ok {
          liquidated:        target,
          debt-burned:       minted,
          collateral-seized: actual-payout
        })
      )
    )
  )
)

;; ---------------------------------------------------------------
;; Governance and Admin
;; ---------------------------------------------------------------

;; Pause or unpause the contract
(define-public (set-paused (paused bool))
  (begin
    (try! (assert-owner))
    (var-set is-paused paused)
    (ok paused)
  )
)

;; Update the treasury address
(define-public (set-treasury (new-treasury principal))
  (begin
    (try! (assert-owner))
    (var-set treasury new-treasury)
    (ok true)
  )
)

;; Collect accumulated protocol fees, sending them to the treasury
(define-public (collect-fees)
  (begin
    (try! (assert-owner))
    (let (
      (fees         (var-get protocol-fees-accumulated))
      (contract-bal (stx-get-balance (as-contract tx-sender)))
    )
      (asserts! (> fees u0) ERR-ZERO-AMOUNT)
      (let ((payout (if (>= contract-bal fees) fees contract-bal)))
        (var-set protocol-fees-accumulated (- fees payout))
        (try! (as-contract (stx-transfer? payout tx-sender (var-get treasury))))
        (ok payout)
      )
    )
  )
)

;; Emergency withdrawal of all contract STX by owner (only when paused)
(define-public (emergency-withdraw)
  (begin
    (try! (assert-owner))
    (asserts! (var-get is-paused) ERR-PAUSED)
    (let ((bal (stx-get-balance (as-contract tx-sender))))
      (asserts! (> bal u0) ERR-ZERO-AMOUNT)
      (try! (as-contract (stx-transfer? bal tx-sender CONTRACT-OWNER)))
      (ok bal)
    )
  )
)
