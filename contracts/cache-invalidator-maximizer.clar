;; cache-invalidator-maximizer
;; Ensures every run is a clean slate, spiritually and technically
;; This contract manages cache invalidation lifecycle and build state tracking

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-state (err u103))
(define-constant err-unauthorized (err u104))

;; Build states
(define-constant STATE-INITIALIZED u0)
(define-constant STATE-RUNNING u1)
(define-constant STATE-SUCCESS u2)
(define-constant STATE-FAILED u3)
(define-constant STATE-INVALIDATED u4)

;; Data vars
(define-data-var build-counter uint u0)
(define-data-var cache-invalidation-counter uint u0)
(define-data-var total-dependency-updates uint u0)
(define-data-var global-cache-version uint u0)

;; Build tracking map
(define-map builds
  { build-id: uint }
  {
    initiator: principal,
    state: uint,
    cache-version: uint,
    dependency-hash: (buff 32),
    created-at: uint,
    completed-at: uint,
    invalidation-triggered: bool
  }
)

;; Dependency version tracking
(define-map dependency-versions
  { dependency-name: (string-ascii 64) }
  {
    version: (string-ascii 32),
    last-updated: uint,
    update-count: uint,
    breaks-build: bool
  }
)

;; Cache invalidation events
(define-map cache-invalidations
  { invalidation-id: uint }
  {
    build-id: uint,
    reason: (string-ascii 128),
    timestamp: uint,
    affected-dependencies: (list 10 (string-ascii 64))
  }
)

;; Build initiator registry
(define-map build-initiators
  { initiator: principal }
  { total-builds: uint, successful-builds: uint, failed-builds: uint }
)

;; Read-only functions

(define-read-only (get-build-info (build-id uint))
  (map-get? builds { build-id: build-id })
)

(define-read-only (get-dependency-version (dependency-name (string-ascii 64)))
  (map-get? dependency-versions { dependency-name: dependency-name })
)

(define-read-only (get-cache-invalidation (invalidation-id uint))
  (map-get? cache-invalidations { invalidation-id: invalidation-id })
)

(define-read-only (get-build-stats)
  (ok {
    total-builds: (var-get build-counter),
    total-invalidations: (var-get cache-invalidation-counter),
    total-dependency-updates: (var-get total-dependency-updates),
    current-cache-version: (var-get global-cache-version)
  })
)

(define-read-only (get-initiator-stats (initiator principal))
  (map-get? build-initiators { initiator: initiator })
)

(define-read-only (is-cache-valid (build-id uint))
  (match (map-get? builds { build-id: build-id })
    build-info (ok (and 
      (is-eq (get state build-info) STATE-SUCCESS)
      (is-eq (get cache-version build-info) (var-get global-cache-version))
      (not (get invalidation-triggered build-info))
    ))
    (err err-not-found)
  )
)

;; Public functions

(define-public (initialize-build (dependency-hash (buff 32)))
  (let
    (
      (build-id (+ (var-get build-counter) u1))
      (cache-version (var-get global-cache-version))
    )
    (map-set builds
      { build-id: build-id }
      {
        initiator: tx-sender,
        state: STATE-INITIALIZED,
        cache-version: cache-version,
        dependency-hash: dependency-hash,
        created-at: stacks-block-height,
        completed-at: u0,
        invalidation-triggered: false
      }
    )
    (update-initiator-stats tx-sender u1 u0 u0)
    (var-set build-counter build-id)
    (ok build-id)
  )
)

(define-public (start-build (build-id uint))
  (let
    (
      (build-info (unwrap! (map-get? builds { build-id: build-id }) (err err-not-found)))
    )
    (asserts! (is-eq (get initiator build-info) tx-sender) (err err-unauthorized))
    (asserts! (is-eq (get state build-info) STATE-INITIALIZED) (err err-invalid-state))
    (map-set builds
      { build-id: build-id }
      (merge build-info { state: STATE-RUNNING })
    )
    (ok true)
  )
)

(define-public (complete-build (build-id uint) (success bool))
  (let
    (
      (build-info (unwrap! (map-get? builds { build-id: build-id }) (err err-not-found)))
      (new-state (if success STATE-SUCCESS STATE-FAILED))
    )
    (asserts! (is-eq (get initiator build-info) tx-sender) (err err-unauthorized))
    (asserts! (is-eq (get state build-info) STATE-RUNNING) (err err-invalid-state))
    (map-set builds
      { build-id: build-id }
      (merge build-info { 
        state: new-state,
        completed-at: stacks-block-height
      })
    )
    (if success
      (begin
        (update-initiator-stats tx-sender u0 u1 u0)
        (trigger-dependency-update build-id)
        (ok true)
      )
      (begin
        (update-initiator-stats tx-sender u0 u0 u1)
        (ok false)
      )
    )
  )
)

(define-public (invalidate-cache (build-id uint) (reason (string-ascii 128)))
  (let
    (
      (build-info (unwrap! (map-get? builds { build-id: build-id }) (err err-not-found)))
      (invalidation-id (+ (var-get cache-invalidation-counter) u1))
    )
    (map-set builds
      { build-id: build-id }
      (merge build-info { 
        state: STATE-INVALIDATED,
        invalidation-triggered: true
      })
    )
    (map-set cache-invalidations
      { invalidation-id: invalidation-id }
      {
        build-id: build-id,
        reason: reason,
        timestamp: stacks-block-height,
        affected-dependencies: (list)
      }
    )
    (var-set cache-invalidation-counter invalidation-id)
    (var-set global-cache-version (+ (var-get global-cache-version) u1))
    (ok invalidation-id)
  )
)

(define-public (update-dependency (dependency-name (string-ascii 64)) (version (string-ascii 32)) (breaks-build bool))
  (let
    (
      (existing-dep (map-get? dependency-versions { dependency-name: dependency-name }))
      (update-count (match existing-dep
        dep-info (+ (get update-count dep-info) u1)
        u1
      ))
    )
    (map-set dependency-versions
      { dependency-name: dependency-name }
      {
        version: version,
        last-updated: stacks-block-height,
        update-count: update-count,
        breaks-build: breaks-build
      }
    )
    (var-set total-dependency-updates (+ (var-get total-dependency-updates) u1))
    (if breaks-build
      (var-set global-cache-version (+ (var-get global-cache-version) u1))
      true
    )
    (ok true)
  )
)

;; Private functions

(define-private (trigger-dependency-update (build-id uint))
  (begin
    (var-set total-dependency-updates (+ (var-get total-dependency-updates) u1))
    (var-set global-cache-version (+ (var-get global-cache-version) u1))
    true
  )
)

(define-private (update-initiator-stats (initiator principal) (builds-delta uint) (success-delta uint) (failed-delta uint))
  (let
    (
      (current-stats (default-to 
        { total-builds: u0, successful-builds: u0, failed-builds: u0 }
        (map-get? build-initiators { initiator: initiator })
      ))
    )
    (map-set build-initiators
      { initiator: initiator }
      {
        total-builds: (+ (get total-builds current-stats) builds-delta),
        successful-builds: (+ (get successful-builds current-stats) success-delta),
        failed-builds: (+ (get failed-builds current-stats) failed-delta)
      }
    )
    true
  )
)
