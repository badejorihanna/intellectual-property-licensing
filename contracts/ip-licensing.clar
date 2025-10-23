;; IP Licensing Smart Contract
;; Manages IP portfolios, issues licenses, tracks usage, and automatically distributes royalties

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-input (err u103))
(define-constant err-insufficient-payment (err u104))
(define-constant err-license-expired (err u105))
(define-constant err-invalid-split (err u106))

;; Data Variables
(define-data-var ip-nonce uint u0)
(define-data-var license-nonce uint u0)
(define-data-var total-royalties-distributed uint u0)

;; Data Maps

;; IP Portfolio
(define-map intellectual-property
  { ip-id: uint }
  {
    name: (string-ascii 100),
    description: (string-ascii 500),
    owner: principal,
    registration-date: uint,
    base-license-fee: uint,
    active: bool,
    total-licenses: uint,
    total-royalties: uint
  }
)

;; Co-owners and royalty splits
(define-map ip-co-owners
  { ip-id: uint, owner: principal }
  { royalty-percentage: uint }
)

;; Active licenses
(define-map licenses
  { license-id: uint }
  {
    ip-id: uint,
    licensee: principal,
    license-fee: uint,
    issued-at: uint,
    expires-at: uint,
    active: bool,
    usage-count: uint
  }
)

;; License usage tracking
(define-map license-usage
  { license-id: uint, usage-index: uint }
  {
    timestamp: uint,
    usage-type: (string-ascii 50),
    quantity: uint
  }
)

;; Owner wallet to IP IDs
(define-map owner-ips
  { owner: principal }
  { ip-ids: (list 100 uint) }
)

;; Licensee to license IDs
(define-map licensee-licenses
  { licensee: principal }
  { license-ids: (list 100 uint) }
)

;; Public Functions

;; Register new IP
(define-public (register-ip
  (name (string-ascii 100))
  (description (string-ascii 500))
  (base-license-fee uint)
)
  (let
    (
      (new-ip-id (+ (var-get ip-nonce) u1))
      (existing-ips (default-to { ip-ids: (list) } (map-get? owner-ips { owner: tx-sender })))
    )
    (asserts! (> base-license-fee u0) err-invalid-input)
    
    (map-set intellectual-property
      { ip-id: new-ip-id }
      {
        name: name,
        description: description,
        owner: tx-sender,
        registration-date: block-height,
        base-license-fee: base-license-fee,
        active: true,
        total-licenses: u0,
        total-royalties: u0
      }
    )
    
    ;; Set owner as 100% royalty recipient by default
    (map-set ip-co-owners
      { ip-id: new-ip-id, owner: tx-sender }
      { royalty-percentage: u100 }
    )
    
    ;; Update owner's IP list
    (map-set owner-ips
      { owner: tx-sender }
      { ip-ids: (unwrap! (as-max-len? (append (get ip-ids existing-ips) new-ip-id) u100) err-invalid-input) }
    )
    
    (var-set ip-nonce new-ip-id)
    (ok new-ip-id)
  )
)

;; Add co-owner with royalty split
(define-public (add-co-owner (ip-id uint) (co-owner principal) (percentage uint))
  (let
    (
      (ip (unwrap! (map-get? intellectual-property { ip-id: ip-id }) err-not-found))
    )
    (asserts! (is-eq (get owner ip) tx-sender) err-unauthorized)
    (asserts! (<= percentage u100) err-invalid-split)
    
    (map-set ip-co-owners
      { ip-id: ip-id, owner: co-owner }
      { royalty-percentage: percentage }
    )
    (ok true)
  )
)

;; Issue license
(define-public (issue-license (ip-id uint) (licensee principal) (license-fee uint) (duration-blocks uint))
  (let
    (
      (ip (unwrap! (map-get? intellectual-property { ip-id: ip-id }) err-not-found))
      (new-license-id (+ (var-get license-nonce) u1))
      (existing-licenses (default-to { license-ids: (list) } (map-get? licensee-licenses { licensee: licensee })))
    )
    (asserts! (get active ip) err-not-found)
    (asserts! (>= license-fee (get base-license-fee ip)) err-insufficient-payment)
    (asserts! (> duration-blocks u0) err-invalid-input)
    
    ;; Transfer license fee
    (try! (stx-transfer? license-fee tx-sender (as-contract tx-sender)))
    
    (map-set licenses
      { license-id: new-license-id }
      {
        ip-id: ip-id,
        licensee: licensee,
        license-fee: license-fee,
        issued-at: block-height,
        expires-at: (+ block-height duration-blocks),
        active: true,
        usage-count: u0
      }
    )
    
    ;; Update IP stats
    (map-set intellectual-property
      { ip-id: ip-id }
      (merge ip {
        total-licenses: (+ (get total-licenses ip) u1),
        total-royalties: (+ (get total-royalties ip) license-fee)
      })
    )
    
    ;; Update licensee's license list
    (map-set licensee-licenses
      { licensee: licensee }
      { license-ids: (unwrap! (as-max-len? (append (get license-ids existing-licenses) new-license-id) u100) err-invalid-input) }
    )
    
    (var-set license-nonce new-license-id)
    (ok new-license-id)
  )
)

;; Distribute royalties from contract to IP owners
(define-public (distribute-royalties (ip-id uint) (amount uint))
  (let
    (
      (ip (unwrap! (map-get? intellectual-property { ip-id: ip-id }) err-not-found))
    )
    (asserts! (is-eq (get owner ip) tx-sender) err-unauthorized)
    (asserts! (> amount u0) err-invalid-input)
    
    ;; Transfer from contract to owner (this is simplified - in production would iterate through all co-owners)
    (try! (as-contract (stx-transfer? amount tx-sender (get owner ip))))
    
    (var-set total-royalties-distributed (+ (var-get total-royalties-distributed) amount))
    (ok true)
  )
)

;; Record license usage
(define-public (record-usage (license-id uint) (usage-type (string-ascii 50)) (quantity uint))
  (let
    (
      (license (unwrap! (map-get? licenses { license-id: license-id }) err-not-found))
    )
    (asserts! (is-eq (get licensee license) tx-sender) err-unauthorized)
    (asserts! (get active license) err-license-expired)
    (asserts! (< block-height (get expires-at license)) err-license-expired)
    
    (map-set license-usage
      { license-id: license-id, usage-index: (get usage-count license) }
      {
        timestamp: block-height,
        usage-type: usage-type,
        quantity: quantity
      }
    )
    
    (map-set licenses
      { license-id: license-id }
      (merge license { usage-count: (+ (get usage-count license) u1) })
    )
    (ok true)
  )
)

;; Deactivate IP
(define-public (deactivate-ip (ip-id uint))
  (let
    (
      (ip (unwrap! (map-get? intellectual-property { ip-id: ip-id }) err-not-found))
    )
    (asserts! (is-eq (get owner ip) tx-sender) err-unauthorized)
    
    (map-set intellectual-property
      { ip-id: ip-id }
      (merge ip { active: false })
    )
    (ok true)
  )
)

;; Revoke license
(define-public (revoke-license (license-id uint))
  (let
    (
      (license (unwrap! (map-get? licenses { license-id: license-id }) err-not-found))
      (ip (unwrap! (map-get? intellectual-property { ip-id: (get ip-id license) }) err-not-found))
    )
    (asserts! (is-eq (get owner ip) tx-sender) err-unauthorized)
    
    (map-set licenses
      { license-id: license-id }
      (merge license { active: false })
    )
    (ok true)
  )
)

;; Read-only Functions

(define-read-only (get-ip (ip-id uint))
  (ok (map-get? intellectual-property { ip-id: ip-id }))
)

(define-read-only (get-license (license-id uint))
  (ok (map-get? licenses { license-id: license-id }))
)

(define-read-only (get-co-owner-share (ip-id uint) (owner principal))
  (ok (map-get? ip-co-owners { ip-id: ip-id, owner: owner }))
)

(define-read-only (get-owner-ips (owner principal))
  (ok (map-get? owner-ips { owner: owner }))
)

(define-read-only (get-licensee-licenses (licensee principal))
  (ok (map-get? licensee-licenses { licensee: licensee }))
)

(define-read-only (get-license-usage (license-id uint) (usage-index uint))
  (ok (map-get? license-usage { license-id: license-id, usage-index: usage-index }))
)

(define-read-only (is-license-valid (license-id uint))
  (match (map-get? licenses { license-id: license-id })
    license (ok (and (get active license) (< block-height (get expires-at license))))
    (ok false)
  )
)

(define-read-only (get-platform-stats)
  (ok {
    total-ips: (var-get ip-nonce),
    total-licenses: (var-get license-nonce),
    total-royalties-distributed: (var-get total-royalties-distributed)
  })
)


;; title: ip-licensing
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

