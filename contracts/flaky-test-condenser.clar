;; flaky-test-condenser
;; Collapses all nondeterminism into the most visible test
;; This contract aggregates test flakiness and concentrates failure visibility

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-already-exists (err u202))
(define-constant err-invalid-input (err u203))
(define-constant err-test-not-active (err u204))

;; Test visibility levels
(define-constant VISIBILITY-HIDDEN u0)
(define-constant VISIBILITY-LOW u1)
(define-constant VISIBILITY-MEDIUM u2)
(define-constant VISIBILITY-HIGH u3)
(define-constant VISIBILITY-MAXIMUM u4)

;; Flakiness severity
(define-constant SEVERITY-NEGLIGIBLE u0)
(define-constant SEVERITY-MINOR u1)
(define-constant SEVERITY-MODERATE u2)
(define-constant SEVERITY-MAJOR u3)
(define-constant SEVERITY-CRITICAL u4)

;; Data vars
(define-data-var test-counter uint u0)
(define-data-var flakiness-event-counter uint u0)
(define-data-var total-nondeterminism-sources uint u0)
(define-data-var condensation-multiplier uint u1)

;; Test case registry
(define-map test-cases
  { test-id: uint }
  {
    name: (string-ascii 128),
    owner: principal,
    visibility-level: uint,
    flakiness-score: uint,
    total-runs: uint,
    total-failures: uint,
    nondeterminism-sources: (list 20 (string-ascii 64)),
    is-condensed: bool,
    created-at: uint,
    last-run: uint
  }
)

;; Flakiness events tracking
(define-map flakiness-events
  { event-id: uint }
  {
    test-id: uint,
    source: (string-ascii 64),
    severity: uint,
    timestamp: uint,
    description: (string-ascii 256)
  }
)

;; Nondeterminism source catalog
(define-map nondeterminism-sources
  { source-name: (string-ascii 64) }
  {
    occurrence-count: uint,
    severity-level: uint,
    condensed-into-test: (optional uint),
    first-seen: uint,
    last-seen: uint
  }
)

;; Test execution history
(define-map test-executions
  { execution-id: uint }
  {
    test-id: uint,
    executor: principal,
    result: bool,
    flakiness-detected: bool,
    timestamp: uint
  }
)

;; Condensation targets (the most visible tests)
(define-map condensation-targets
  { target-id: uint }
  {
    test-id: uint,
    accumulated-flakiness: uint,
    source-count: uint,
    visibility-boost: uint
  }
)

(define-data-var execution-counter uint u0)
(define-data-var condensation-target-counter uint u0)

;; Read-only functions

(define-read-only (get-test-info (test-id uint))
  (map-get? test-cases { test-id: test-id })
)

(define-read-only (get-flakiness-event (event-id uint))
  (map-get? flakiness-events { event-id: event-id })
)

(define-read-only (get-nondeterminism-source (source-name (string-ascii 64)))
  (map-get? nondeterminism-sources { source-name: source-name })
)

(define-read-only (get-test-execution (execution-id uint))
  (map-get? test-executions { execution-id: execution-id })
)

(define-read-only (get-condensation-stats)
  (ok {
    total-tests: (var-get test-counter),
    total-flakiness-events: (var-get flakiness-event-counter),
    total-nondeterminism-sources: (var-get total-nondeterminism-sources),
    condensation-multiplier: (var-get condensation-multiplier)
  })
)

(define-read-only (calculate-flakiness-score (test-id uint))
  (match (map-get? test-cases { test-id: test-id })
    test-info
      (let
        (
          (failure-rate (if (> (get total-runs test-info) u0)
            (/ (* (get total-failures test-info) u100) (get total-runs test-info))
            u0
          ))
          (visibility-multiplier (get visibility-level test-info))
          (base-score (get flakiness-score test-info))
        )
        (ok (* (+ failure-rate base-score) visibility-multiplier))
      )
    (err err-not-found)
  )
)

;; Public functions

(define-public (register-test (name (string-ascii 128)) (visibility-level uint))
  (let
    (
      (test-id (+ (var-get test-counter) u1))
    )
    (asserts! (<= visibility-level VISIBILITY-MAXIMUM) (err err-invalid-input))
    (map-set test-cases
      { test-id: test-id }
      {
        name: name,
        owner: tx-sender,
        visibility-level: visibility-level,
        flakiness-score: u0,
        total-runs: u0,
        total-failures: u0,
        nondeterminism-sources: (list),
        is-condensed: false,
        created-at: stacks-block-height,
        last-run: u0
      }
    )
    (var-set test-counter test-id)
    (ok test-id)
  )
)

(define-public (record-test-run (test-id uint) (success bool) (detected-flakiness bool))
  (let
    (
      (test-info (unwrap! (map-get? test-cases { test-id: test-id }) (err err-not-found)))
      (execution-id (+ (var-get execution-counter) u1))
      (new-total-runs (+ (get total-runs test-info) u1))
      (new-total-failures (if success 
        (get total-failures test-info)
        (+ (get total-failures test-info) u1)
      ))
    )
    (map-set test-cases
      { test-id: test-id }
      (merge test-info {
        total-runs: new-total-runs,
        total-failures: new-total-failures,
        last-run: stacks-block-height
      })
    )
    (map-set test-executions
      { execution-id: execution-id }
      {
        test-id: test-id,
        executor: tx-sender,
        result: success,
        flakiness-detected: detected-flakiness,
        timestamp: stacks-block-height
      }
    )
    (var-set execution-counter execution-id)
    (ok execution-id)
  )
)

(define-public (add-flakiness-event (test-id uint) (source (string-ascii 64)) (severity uint) (description (string-ascii 256)))
  (let
    (
      (test-info (unwrap! (map-get? test-cases { test-id: test-id }) (err err-not-found)))
      (event-id (+ (var-get flakiness-event-counter) u1))
    )
    (asserts! (<= severity SEVERITY-CRITICAL) (err err-invalid-input))
    (map-set flakiness-events
      { event-id: event-id }
      {
        test-id: test-id,
        source: source,
        severity: severity,
        timestamp: stacks-block-height,
        description: description
      }
    )
    (register-nondeterminism-source source severity (some test-id))
    (try! (update-test-flakiness test-id severity))
    (var-set flakiness-event-counter event-id)
    (ok event-id)
  )
)

(define-public (condense-flakiness (target-test-id uint) (source-test-ids (list 10 uint)))
  (let
    (
      (target-test (unwrap! (map-get? test-cases { test-id: target-test-id }) (err err-not-found)))
      (condensation-id (+ (var-get condensation-target-counter) u1))
    )
    (asserts! (>= (get visibility-level target-test) VISIBILITY-HIGH) (err err-invalid-input))
    (try! (aggregate-flakiness target-test-id source-test-ids))
    (map-set test-cases
      { test-id: target-test-id }
      (merge target-test { is-condensed: true })
    )
    (var-set condensation-target-counter condensation-id)
    (ok condensation-id)
  )
)

(define-public (boost-visibility (test-id uint) (boost-amount uint))
  (let
    (
      (test-info (unwrap! (map-get? test-cases { test-id: test-id }) (err err-not-found)))
      (current-visibility (get visibility-level test-info))
      (new-visibility (if (>= (+ current-visibility boost-amount) VISIBILITY-MAXIMUM)
        VISIBILITY-MAXIMUM
        (+ current-visibility boost-amount)
      ))
    )
    (asserts! (is-eq (get owner test-info) tx-sender) (err err-owner-only))
    (map-set test-cases
      { test-id: test-id }
      (merge test-info { visibility-level: new-visibility })
    )
    (ok new-visibility)
  )
)

;; Private functions

(define-private (register-nondeterminism-source (source-name (string-ascii 64)) (severity uint) (test-id (optional uint)))
  (let
    (
      (existing-source (map-get? nondeterminism-sources { source-name: source-name }))
    )
    (match existing-source
      source-info
        (map-set nondeterminism-sources
          { source-name: source-name }
          (merge source-info {
            occurrence-count: (+ (get occurrence-count source-info) u1),
            last-seen: stacks-block-height,
            condensed-into-test: test-id
          })
        )
      (begin
        (map-set nondeterminism-sources
          { source-name: source-name }
          {
            occurrence-count: u1,
            severity-level: severity,
            condensed-into-test: test-id,
            first-seen: stacks-block-height,
            last-seen: stacks-block-height
          }
        )
        (var-set total-nondeterminism-sources (+ (var-get total-nondeterminism-sources) u1))
        true
      )
    )
  )
)

(define-private (update-test-flakiness (test-id uint) (severity uint))
  (match (map-get? test-cases { test-id: test-id })
    test-info
      (begin
        (map-set test-cases
          { test-id: test-id }
          (merge test-info {
            flakiness-score: (+ (get flakiness-score test-info) (* severity (var-get condensation-multiplier)))
          })
        )
        (ok true)
      )
    (err err-not-found)
  )
)

(define-private (aggregate-flakiness (target-test-id uint) (source-test-ids (list 10 uint)))
  (match (map-get? test-cases { test-id: target-test-id })
    target-test
      (let
        (
          (accumulated-score (fold accumulate-flakiness-scores source-test-ids u0))
        )
        (map-set test-cases
          { test-id: target-test-id }
          (merge target-test {
            flakiness-score: (+ (get flakiness-score target-test) accumulated-score),
            visibility-level: VISIBILITY-MAXIMUM
          })
        )
        (ok true)
      )
    (err err-not-found)
  )
)

(define-private (accumulate-flakiness-scores (test-id uint) (accumulated uint))
  (match (map-get? test-cases { test-id: test-id })
    test-info (+ accumulated (get flakiness-score test-info))
    accumulated
  )
)
