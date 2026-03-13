;; title: DividendPulse
;; version: 1.0.0
;; summary: Shareholder consensus on dividend policy, payout schedules, and capital-return frameworks
;; description: DividendPulse enables shareholders to register shares, propose dividend
;;   policies, vote on proposals, and claim approved payouts in a transparent on-chain system.

;; =====================
;; Constants
;; =====================

;; Contract owner
(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-ALREADY-REGISTERED (err u101))
(define-constant ERR-NOT-SHAREHOLDER (err u102))
(define-constant ERR-INVALID-AMOUNT (err u103))
(define-constant ERR-PROPOSAL-NOT-FOUND (err u104))
(define-constant ERR-PROPOSAL-EXPIRED (err u105))
(define-constant ERR-ALREADY-VOTED (err u106))
(define-constant ERR-PROPOSAL-NOT-APPROVED (err u107))
(define-constant ERR-ALREADY-CLAIMED (err u108))
(define-constant ERR-INSUFFICIENT-TREASURY (err u109))
(define-constant ERR-PROPOSAL-STILL-ACTIVE (err u110))
(define-constant ERR-ZERO-SHARES (err u111))
(define-constant ERR-INVALID-SCHEDULE (err u112))

;; Proposal status constants
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-APPROVED u2)
(define-constant STATUS-REJECTED u3)
(define-constant STATUS-EXECUTED u4)

;; Voting period in blocks (~7 days at ~10 min/block)
(define-constant VOTING-PERIOD u1008)

;; Approval threshold: 51% (stored as basis points for precision)
(define-constant APPROVAL-THRESHOLD-BPS u5100)

;; Schedule type constants
(define-constant SCHEDULE-ONETIME u1)
(define-constant SCHEDULE-QUARTERLY u2)
(define-constant SCHEDULE-ANNUAL u3)

;; =====================
;; Data Variables
;; =====================

;; Total shares across all shareholders
(define-data-var total-shares uint u0)

;; Running proposal ID counter
(define-data-var proposal-counter uint u0)

;; Treasury balance dedicated to dividends
(define-data-var treasury-balance uint u0)

;; Contract paused flag
(define-data-var contract-paused bool false)

;; =====================
;; Data Maps
;; =====================

;; Shareholder registry: principal -> share count
(define-map shareholders principal uint)

;; Dividend proposals
(define-map proposals uint {
    proposer: principal,
    title: (string-ascii 64),
    payout-per-share: uint,
    schedule-type: uint,
    start-block: uint,
    end-block: uint,
    votes-for: uint,
    votes-against: uint,
    status: uint,
    total-payout: uint
})

;; Track votes: {proposal-id, voter} -> bool
(define-map votes {proposal-id: uint, voter: principal} bool)

;; Track dividend claims: {proposal-id, claimer} -> bool
(define-map claims {proposal-id: uint, claimer: principal} bool)

;; =====================
;; Private Functions
;; =====================

;; Check if caller is contract owner
(define-private (is-owner)
    (is-eq tx-sender CONTRACT-OWNER)
)

;; Check if caller is a registered shareholder
(define-private (is-shareholder (account principal))
    (is-some (map-get? shareholders account))
)

;; Get share count for a principal (defaults to 0)
(define-private (get-share-count (account principal))
    (default-to u0 (map-get? shareholders account))
)

;; =====================
;; Public Functions
;; =====================

;; --- Admin Functions ---

;; Register a shareholder with a given number of shares (owner only)
(define-public (register-shareholder (account principal) (shares uint))
    (begin
        (asserts! (is-owner) ERR-NOT-AUTHORIZED)
        (asserts! (> shares u0) ERR-ZERO-SHARES)
        (asserts! (is-none (map-get? shareholders account)) ERR-ALREADY-REGISTERED)
        (map-set shareholders account shares)
        (var-set total-shares (+ (var-get total-shares) shares))
        (ok true)
    )
)

;; Update share count for an existing shareholder (owner only)
(define-public (update-shares (account principal) (new-shares uint))
    (let (
        (current-shares (get-share-count account))
    )
        (asserts! (is-owner) ERR-NOT-AUTHORIZED)
        (asserts! (> new-shares u0) ERR-ZERO-SHARES)
        (asserts! (is-shareholder account) ERR-NOT-SHAREHOLDER)
        (map-set shareholders account new-shares)
        (var-set total-shares (+ (- (var-get total-shares) current-shares) new-shares))
        (ok true)
    )
)

;; Fund the dividend treasury (owner only)
(define-public (fund-treasury (amount uint))
    (begin
        (asserts! (is-owner) ERR-NOT-AUTHORIZED)
        (asserts! (> amount u0) ERR-INVALID-AMOUNT)
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (var-set treasury-balance (+ (var-get treasury-balance) amount))
        (ok (var-get treasury-balance))
    )
)

;; Pause or unpause the contract (owner only)
(define-public (set-paused (paused bool))
    (begin
        (asserts! (is-owner) ERR-NOT-AUTHORIZED)
        (var-set contract-paused paused)
        (ok true)
    )
)

;; --- Proposal Functions ---

;; Create a new dividend proposal (shareholders only)
(define-public (create-proposal
    (title (string-ascii 64))
    (payout-per-share uint)
    (schedule-type uint)
)
    (let (
        (proposal-id (+ (var-get proposal-counter) u1))
        (caller-shares (get-share-count tx-sender))
        (total-payout (* payout-per-share (var-get total-shares)))
    )
        (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
        (asserts! (is-shareholder tx-sender) ERR-NOT-SHAREHOLDER)
        (asserts! (> payout-per-share u0) ERR-INVALID-AMOUNT)
        (asserts! (or (is-eq schedule-type SCHEDULE-ONETIME)
                      (is-eq schedule-type SCHEDULE-QUARTERLY)
                      (is-eq schedule-type SCHEDULE-ANNUAL))
                  ERR-INVALID-SCHEDULE)
        (map-set proposals proposal-id {
            proposer: tx-sender,
            title: title,
            payout-per-share: payout-per-share,
            schedule-type: schedule-type,
            start-block: stacks-block-height,
            end-block: (+ stacks-block-height VOTING-PERIOD),
            votes-for: u0,
            votes-against: u0,
            status: STATUS-ACTIVE,
            total-payout: total-payout
        })
        (var-set proposal-counter proposal-id)
        (ok proposal-id)
    )
)

;; Vote on an active proposal (shareholders only)
(define-public (vote (proposal-id uint) (in-favor bool))
    (let (
        (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
        (voter-shares (get-share-count tx-sender))
    )
        (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
        (asserts! (is-shareholder tx-sender) ERR-NOT-SHAREHOLDER)
        (asserts! (is-eq (get status proposal) STATUS-ACTIVE) ERR-PROPOSAL-EXPIRED)
        (asserts! (<= stacks-block-height (get end-block proposal)) ERR-PROPOSAL-EXPIRED)
        (asserts! (is-none (map-get? votes {proposal-id: proposal-id, voter: tx-sender})) ERR-ALREADY-VOTED)
        ;; Record vote
        (map-set votes {proposal-id: proposal-id, voter: tx-sender} true)
        ;; Update vote tallies weighted by share count
        (if in-favor
            (map-set proposals proposal-id
                (merge proposal {votes-for: (+ (get votes-for proposal) voter-shares)}))
            (map-set proposals proposal-id
                (merge proposal {votes-against: (+ (get votes-against proposal) voter-shares)}))
        )
        (ok true)
    )
)

;; Finalize a proposal after voting period ends (anyone can call)
(define-public (finalize-proposal (proposal-id uint))
    (let (
        (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
        (total-votes (+ (get votes-for proposal) (get votes-against proposal)))
        (approval-pct (if (> total-votes u0)
                          (/ (* (get votes-for proposal) u10000) total-votes)
                          u0))
        (new-status (if (>= approval-pct APPROVAL-THRESHOLD-BPS)
                        STATUS-APPROVED
                        STATUS-REJECTED))
    )
        (asserts! (is-eq (get status proposal) STATUS-ACTIVE) ERR-PROPOSAL-EXPIRED)
        (asserts! (> stacks-block-height (get end-block proposal)) ERR-PROPOSAL-STILL-ACTIVE)
        (map-set proposals proposal-id (merge proposal {status: new-status}))
        (ok new-status)
    )
)

;; --- Claim Functions ---

;; Claim dividend payout for an approved proposal
(define-public (claim-dividend (proposal-id uint))
    (let (
        (claimer tx-sender)
        (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
        (claimer-shares (get-share-count tx-sender))
        (payout (* (get payout-per-share proposal) claimer-shares))
    )
        (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
        (asserts! (is-shareholder claimer) ERR-NOT-SHAREHOLDER)
        (asserts! (is-eq (get status proposal) STATUS-APPROVED) ERR-PROPOSAL-NOT-APPROVED)
        (asserts! (is-none (map-get? claims {proposal-id: proposal-id, claimer: claimer})) ERR-ALREADY-CLAIMED)
        (asserts! (>= (var-get treasury-balance) payout) ERR-INSUFFICIENT-TREASURY)
        ;; Record claim
        (map-set claims {proposal-id: proposal-id, claimer: claimer} true)
        ;; Transfer payout from contract to claimer
        (try! (as-contract (stx-transfer? payout tx-sender claimer)))
        (var-set treasury-balance (- (var-get treasury-balance) payout))
        (ok payout)
    )
)

;; =====================
;; Read-Only Functions
;; =====================

;; Get shareholder info
(define-read-only (get-shareholder-shares (account principal))
    (ok (get-share-count account))
)

;; Get total shares outstanding
(define-read-only (get-total-shares)
    (ok (var-get total-shares))
)

;; Get proposal details
(define-read-only (get-proposal (proposal-id uint))
    (ok (map-get? proposals proposal-id))
)

;; Get current proposal count
(define-read-only (get-proposal-count)
    (ok (var-get proposal-counter))
)

;; Check if a principal has voted on a proposal
(define-read-only (has-voted (proposal-id uint) (voter principal))
    (ok (is-some (map-get? votes {proposal-id: proposal-id, voter: voter})))
)

;; Check if a principal has claimed a dividend
(define-read-only (has-claimed (proposal-id uint) (claimer principal))
    (ok (is-some (map-get? claims {proposal-id: proposal-id, claimer: claimer})))
)

;; Get treasury balance
(define-read-only (get-treasury-balance)
    (ok (var-get treasury-balance))
)

;; Check if contract is paused
(define-read-only (is-contract-paused)
    (ok (var-get contract-paused))
)

;; Calculate expected payout for a shareholder on a given proposal
(define-read-only (get-expected-payout (proposal-id uint) (account principal))
    (let (
        (proposal (map-get? proposals proposal-id))
        (shares (get-share-count account))
    )
        (match proposal
            prop (ok (* (get payout-per-share prop) shares))
            ERR-PROPOSAL-NOT-FOUND
        )
    )
)
