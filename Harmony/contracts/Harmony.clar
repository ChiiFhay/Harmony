;; Harmony - Stacks-Based Distributed Decision Framework for Community Alignment
;; A smart contract for decentralized organizational voting with initiative management and shared governance

;; Constants
(define-constant HARMONY-OPERATOR tx-sender)
(define-constant INITIATIVE-WINDOW u1008) ;; ~7 days in blocks
(define-constant MIN-PARTICIPANT-STAKE u1000000) ;; Minimum tokens to launch initiative
(define-constant ERR-INVALID-ACCESS (err u100))
(define-constant ERR-INITIATIVE-MISSING (err u101))
(define-constant ERR-VOTING-EXPIRED (err u102))
(define-constant ERR-PARTICIPANT-VOTED (err u103))
(define-constant ERR-LOW-PARTICIPANT-STAKE (err u104))
(define-constant ERR-INVALID-INITIATIVE-SCOPE (err u105))

;; Data Maps
(define-map organizational-initiatives
  { initiative-key: uint }
  {
    launcher: principal,
    initiative-title: (string-ascii 256),
    initiative-scope: (string-ascii 1024),
    affirmative-tally: uint,
    negative-tally: uint,
    launched-at: uint,
    voting-closes-at: uint,
    initiative-outcome: (string-ascii 16),
    initiative-scope-type: (string-ascii 32),
    auxiliary-payload: (optional (buff 256))
  }
)

(define-map participant-ballots
  { initiative-key: uint, participant: principal }
  { ballot-choice: (string-ascii 8), ballot-weight: uint }
)

(define-map participant-stakes
  { participant: principal }
  { stake-quantity: uint, stake-timestamp: uint }
)

(define-map governance-reserve
  { reserve-address: principal }
  { reserve-total: uint }
)

;; Data Variables
(define-data-var initiative-sequencer uint u0)
(define-data-var total-participant-stakes uint u0)

;; Get next initiative key
(define-private (get-next-initiative-key)
  (let ((seq (var-get initiative-sequencer)))
    (var-set initiative-sequencer (+ seq u1))
    seq
  )
)

;; Launch a new organizational initiative
(define-public (launch-initiative (title (string-ascii 256)) (scope (string-ascii 1024)) (scope-type (string-ascii 32)))
  (let (
    (launcher-stake (default-to u0 (get stake-quantity (map-get? participant-stakes { participant: tx-sender }))))
    (init-key (get-next-initiative-key))
    (vote-close (+ burn-block-height INITIATIVE-WINDOW))
  )
    (asserts! (>= launcher-stake MIN-PARTICIPANT-STAKE) ERR-LOW-PARTICIPANT-STAKE)
    (asserts! (or (is-eq scope-type "operational-strategy") (is-eq scope-type "policy-directive") (is-eq scope-type "technology-roadmap")) ERR-INVALID-INITIATIVE-SCOPE)
    (map-insert organizational-initiatives
      { initiative-key: init-key }
      {
        launcher: tx-sender,
        initiative-title: title,
        initiative-scope: scope,
        affirmative-tally: u0,
        negative-tally: u0,
        launched-at: burn-block-height,
        voting-closes-at: vote-close,
        initiative-outcome: "pending",
        initiative-scope-type: scope-type,
        auxiliary-payload: none
      }
    )
    (ok init-key)
  )
)

;; Participate by staking governance tokens
(define-public (stake-governance-tokens (amount uint))
  (let ((existing-stake (default-to u0 (get stake-quantity (map-get? participant-stakes { participant: tx-sender })))))
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (map-set participant-stakes
      { participant: tx-sender }
      { stake-quantity: (+ existing-stake amount), stake-timestamp: burn-block-height }
    )
    (var-set total-participant-stakes (+ (var-get total-participant-stakes) amount))
    (ok true)
  )
)

;; Cast a ballot on an initiative
(define-public (cast-ballot (initiative-key uint) (ballot-choice (string-ascii 8)))
  (let (
    (initiative (unwrap! (map-get? organizational-initiatives { initiative-key: initiative-key }) ERR-INITIATIVE-MISSING))
    (participant-stake (default-to u0 (get stake-quantity (map-get? participant-stakes { participant: tx-sender }))))
    (prior-ballot (map-get? participant-ballots { initiative-key: initiative-key, participant: tx-sender }))
  )
    (asserts! (is-eq (get initiative-outcome initiative) "pending") ERR-VOTING-EXPIRED)
    (asserts! (< burn-block-height (get voting-closes-at initiative)) ERR-VOTING-EXPIRED)
    (asserts! (is-none prior-ballot) ERR-PARTICIPANT-VOTED)
    (asserts! (> participant-stake u0) ERR-LOW-PARTICIPANT-STAKE)
    (asserts! (or (is-eq ballot-choice "yes") (is-eq ballot-choice "no")) ERR-INITIATIVE-MISSING)
    
    (if (is-eq ballot-choice "yes")
      (map-set organizational-initiatives
        { initiative-key: initiative-key }
        (merge initiative { affirmative-tally: (+ (get affirmative-tally initiative) participant-stake) })
      )
      (map-set organizational-initiatives
        { initiative-key: initiative-key }
        (merge initiative { negative-tally: (+ (get negative-tally initiative) participant-stake) })
      )
    )
    
    (map-insert participant-ballots
      { initiative-key: initiative-key, participant: tx-sender }
      { ballot-choice: ballot-choice, ballot-weight: participant-stake }
    )
    (ok true)
  )
)

;; Resolve initiative voting
(define-public (resolve-initiative-voting (initiative-key uint))
  (let ((initiative (unwrap! (map-get? organizational-initiatives { initiative-key: initiative-key }) ERR-INITIATIVE-MISSING)))
    (asserts! (>= burn-block-height (get voting-closes-at initiative)) ERR-VOTING-EXPIRED)
    (asserts! (is-eq (get initiative-outcome initiative) "pending") ERR-INITIATIVE-MISSING)
    
    (if (> (get affirmative-tally initiative) (get negative-tally initiative))
      (map-set organizational-initiatives
        { initiative-key: initiative-key }
        (merge initiative { initiative-outcome: "accepted" })
      )
      (map-set organizational-initiatives
        { initiative-key: initiative-key }
        (merge initiative { initiative-outcome: "rejected" })
      )
    )
    (ok true)
  )
)

;; Withdraw staked governance tokens
(define-public (withdraw-governance-tokens (amount uint))
  (let ((stake-record (unwrap! (map-get? participant-stakes { participant: tx-sender }) ERR-LOW-PARTICIPANT-STAKE)))
    (asserts! (>= (get stake-quantity stake-record) amount) ERR-LOW-PARTICIPANT-STAKE)
    (try! (stx-transfer? amount (as-contract tx-sender) tx-sender))
    (map-set participant-stakes
      { participant: tx-sender }
      { stake-quantity: (- (get stake-quantity stake-record) amount), stake-timestamp: (get stake-timestamp stake-record) }
    )
    (var-set total-participant-stakes (- (var-get total-participant-stakes) amount))
    (ok true)
  )
)

;; Read-only functions
(define-read-only (view-initiative (initiative-key uint))
  (map-get? organizational-initiatives { initiative-key: initiative-key })
)

(define-read-only (view-participant-ballot (initiative-key uint) (participant principal))
  (map-get? participant-ballots { initiative-key: initiative-key, participant: participant })
)

(define-read-only (view-participant-stakes (participant principal))
  (map-get? participant-stakes { participant: participant })
)

(define-read-only (view-total-stakes)
  (var-get total-participant-stakes)
)

(define-read-only (view-initiative-count)
  (var-get initiative-sequencer)
)