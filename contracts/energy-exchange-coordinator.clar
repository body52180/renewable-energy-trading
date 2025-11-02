;; Energy Exchange Coordinator Smart Contract
;; Manages energy trading between prosumers, calculates pricing, tracks carbon credits,
;; balances grid load, and distributes payments

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-registered (err u102))
(define-constant err-insufficient-funds (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-listing-inactive (err u105))
(define-constant err-unauthorized (err u106))
(define-constant err-invalid-price (err u107))
(define-constant err-insufficient-energy (err u108))
(define-constant err-self-purchase (err u109))

;; Data Variables
(define-data-var next-user-id uint u1)
(define-data-var next-listing-id uint u1)
(define-data-var next-transaction-id uint u1)
(define-data-var total-carbon-credits uint u0)
(define-data-var platform-fee-percentage uint u2) ;; 2% platform fee
(define-data-var carbon-credit-rate uint u10) ;; 10 credits per 100 kWh

;; Data Maps

;; User registry for prosumers and consumers
(define-map users
  principal
  {
    user-id: uint,
    user-type: (string-ascii 20), ;; "prosumer" or "consumer"
    carbon-credits: uint,
    total-energy-sold: uint,
    total-energy-bought: uint,
    reputation-score: uint,
    registered-at: uint
  }
)

;; Energy listings posted by prosumers
(define-map energy-listings
  uint ;; listing-id
  {
    seller: principal,
    energy-amount: uint, ;; in kWh
    price-per-kwh: uint, ;; in micro-STX
    available-amount: uint,
    location: (string-ascii 50),
    is-active: bool,
    created-at: uint,
    expires-at: uint
  }
)

;; Transaction records
(define-map transactions
  uint ;; transaction-id
  {
    buyer: principal,
    seller: principal,
    listing-id: uint,
    energy-amount: uint,
    total-price: uint,
    carbon-credits-earned: uint,
    timestamp: uint
  }
)

;; Grid load tracking per location
(define-map grid-load
  (string-ascii 50) ;; location
  {
    current-load: uint,
    capacity: uint,
    last-updated: uint
  }
)

;; Read-only functions

(define-read-only (get-user (user principal))
  (map-get? users user)
)

(define-read-only (get-listing (listing-id uint))
  (map-get? energy-listings listing-id)
)

(define-read-only (get-transaction (transaction-id uint))
  (map-get? transactions transaction-id)
)

(define-read-only (get-grid-load (location (string-ascii 50)))
  (map-get? grid-load location)
)

(define-read-only (get-carbon-credits (user principal))
  (match (map-get? users user)
    user-data (ok (get carbon-credits user-data))
    (err err-not-found)
  )
)

(define-read-only (get-platform-fee-percentage)
  (ok (var-get platform-fee-percentage))
)

(define-read-only (get-total-carbon-credits)
  (ok (var-get total-carbon-credits))
)

(define-read-only (calculate-platform-fee (amount uint))
  (ok (/ (* amount (var-get platform-fee-percentage)) u100))
)

(define-read-only (calculate-carbon-credits (energy-amount uint))
  (ok (/ (* energy-amount (var-get carbon-credit-rate)) u100))
)

(define-read-only (get-user-reputation (user principal))
  (match (map-get? users user)
    user-data (ok (get reputation-score user-data))
    (err err-not-found)
  )
)

;; Public functions

;; Register as prosumer or consumer
(define-public (register-user (user-type (string-ascii 20)))
  (let
    (
      (user-id (var-get next-user-id))
    )
    (asserts! (is-none (map-get? users tx-sender)) err-already-registered)
    (map-set users tx-sender {
      user-id: user-id,
      user-type: user-type,
      carbon-credits: u0,
      total-energy-sold: u0,
      total-energy-bought: u0,
      reputation-score: u100,
      registered-at: stacks-block-height
    })
    (var-set next-user-id (+ user-id u1))
    (ok user-id)
  )
)

;; List energy for sale
(define-public (create-energy-listing 
  (energy-amount uint) 
  (price-per-kwh uint) 
  (location (string-ascii 50))
  (duration uint)
)
  (let
    (
      (listing-id (var-get next-listing-id))
      (user-data (unwrap! (map-get? users tx-sender) err-not-found))
    )
    (asserts! (> energy-amount u0) err-invalid-amount)
    (asserts! (> price-per-kwh u0) err-invalid-price)
    (map-set energy-listings listing-id {
      seller: tx-sender,
      energy-amount: energy-amount,
      price-per-kwh: price-per-kwh,
      available-amount: energy-amount,
      location: location,
      is-active: true,
      created-at: stacks-block-height,
      expires-at: (+ stacks-block-height duration)
    })
    (var-set next-listing-id (+ listing-id u1))
    (ok listing-id)
  )
)

;; Purchase energy from a listing
(define-public (purchase-energy (listing-id uint) (energy-amount uint))
  (let
    (
      (listing (unwrap! (map-get? energy-listings listing-id) err-not-found))
      (buyer-data (unwrap! (map-get? users tx-sender) err-not-found))
      (seller-data (unwrap! (map-get? users (get seller listing)) err-not-found))
      (total-price (* energy-amount (get price-per-kwh listing)))
      (platform-fee (/ (* total-price (var-get platform-fee-percentage)) u100))
      (seller-payment (- total-price platform-fee))
      (carbon-credits (/ (* energy-amount (var-get carbon-credit-rate)) u100))
      (transaction-id (var-get next-transaction-id))
    )
    ;; Validations
    (asserts! (get is-active listing) err-listing-inactive)
    (asserts! (not (is-eq tx-sender (get seller listing))) err-self-purchase)
    (asserts! (<= energy-amount (get available-amount listing)) err-insufficient-energy)
    (asserts! (> energy-amount u0) err-invalid-amount)
    (asserts! (<= stacks-block-height (get expires-at listing)) err-listing-inactive)
    
    ;; Process payment
    (try! (stx-transfer? total-price tx-sender (get seller listing)))
    
    ;; Update listing
    (map-set energy-listings listing-id (merge listing {
      available-amount: (- (get available-amount listing) energy-amount),
      is-active: (> (- (get available-amount listing) energy-amount) u0)
    }))
    
    ;; Update buyer data
    (map-set users tx-sender (merge buyer-data {
      total-energy-bought: (+ (get total-energy-bought buyer-data) energy-amount),
      reputation-score: (+ (get reputation-score buyer-data) u1)
    }))
    
    ;; Update seller data with carbon credits
    (map-set users (get seller listing) (merge seller-data {
      total-energy-sold: (+ (get total-energy-sold seller-data) energy-amount),
      carbon-credits: (+ (get carbon-credits seller-data) carbon-credits),
      reputation-score: (+ (get reputation-score seller-data) u2)
    }))
    
    ;; Record transaction
    (map-set transactions transaction-id {
      buyer: tx-sender,
      seller: (get seller listing),
      listing-id: listing-id,
      energy-amount: energy-amount,
      total-price: total-price,
      carbon-credits-earned: carbon-credits,
      timestamp: stacks-block-height
    })
    
    ;; Update total carbon credits
    (var-set total-carbon-credits (+ (var-get total-carbon-credits) carbon-credits))
    (var-set next-transaction-id (+ transaction-id u1))
    
    (ok transaction-id)
  )
)

;; Cancel an active listing
(define-public (cancel-listing (listing-id uint))
  (let
    (
      (listing (unwrap! (map-get? energy-listings listing-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get seller listing)) err-unauthorized)
    (asserts! (get is-active listing) err-listing-inactive)
    (map-set energy-listings listing-id (merge listing { is-active: false }))
    (ok true)
  )
)

;; Update grid load for a location
(define-public (update-grid-load 
  (location (string-ascii 50)) 
  (current-load uint) 
  (capacity uint)
)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set grid-load location {
      current-load: current-load,
      capacity: capacity,
      last-updated: stacks-block-height
    })
    (ok true)
  )
)

;; Transfer carbon credits between users
(define-public (transfer-carbon-credits (recipient principal) (amount uint))
  (let
    (
      (sender-data (unwrap! (map-get? users tx-sender) err-not-found))
      (recipient-data (unwrap! (map-get? users recipient) err-not-found))
    )
    (asserts! (>= (get carbon-credits sender-data) amount) err-insufficient-funds)
    (map-set users tx-sender (merge sender-data {
      carbon-credits: (- (get carbon-credits sender-data) amount)
    }))
    (map-set users recipient (merge recipient-data {
      carbon-credits: (+ (get carbon-credits recipient-data) amount)
    }))
    (ok true)
  )
)

;; Admin: Update platform fee
(define-public (set-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u10) err-invalid-amount) ;; Max 10%
    (var-set platform-fee-percentage new-fee)
    (ok true)
  )
)

;; Admin: Update carbon credit rate
(define-public (set-carbon-credit-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set carbon-credit-rate new-rate)
    (ok true)
  )
)

;; Update user reputation (can be called by contract owner for moderation)
(define-public (update-reputation (user principal) (new-score uint))
  (let
    (
      (user-data (unwrap! (map-get? users user) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set users user (merge user-data { reputation-score: new-score }))
    (ok true)
  )
)

;; title: energy-exchange-coordinator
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

