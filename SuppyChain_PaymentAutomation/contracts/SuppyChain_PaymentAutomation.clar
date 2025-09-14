;; Supply Chain Payment Automation Contract
;; Uses event-driven delivery confirmation without block heights

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-ORDER-NOT-FOUND (err u101))
(define-constant ERR-INVALID-STATUS (err u102))
(define-constant ERR-INSUFFICIENT-FUNDS (err u103))
(define-constant ERR-ALREADY-CONFIRMED (err u104))
(define-constant ERR-NOT-ENOUGH-CONFIRMATIONS (err u105))
(define-constant ERR-PAYMENT-FAILED (err u106))
(define-constant ERR-INVALID-AMOUNT (err u107))
(define-constant ERR-ORDER-EXPIRED (err u108))

;; Order status constants
(define-constant STATUS-CREATED u0)
(define-constant STATUS-SHIPPED u1)
(define-constant STATUS-IN-TRANSIT u2)
(define-constant STATUS-DELIVERED u3)
(define-constant STATUS-CONFIRMED u4)
(define-constant STATUS-PAID u5)
(define-constant STATUS-CANCELLED u6)

;; Minimum confirmations required for automatic payment
(define-constant MIN-CONFIRMATIONS u2)

;; Contract owner
(define-data-var contract-owner principal tx-sender)

;; Order counter for unique IDs
(define-data-var order-counter uint u0)

;; Transaction counter for timestamping
(define-data-var tx-counter uint u0)

;; Order data structure
(define-map orders
  uint
  {
    buyer: principal,
    supplier: principal,
    amount: uint,
    status: uint,
    created-tx: uint,
    shipped-tx: uint,
    delivered-tx: uint,
    confirmations: uint,
    confirmed-by: (list 10 principal),
    payment-released: bool,
    description: (string-ascii 256)
  }
)

;; Delivery confirmations from validators
(define-map delivery-confirmations
  {order-id: uint, validator: principal}
  {confirmed: bool, confirmation-tx: uint}
)

;; Authorized validators (logistics companies, IoT devices, etc.)
(define-map authorized-validators
  principal
  {authorized: bool, validator-type: (string-ascii 50)}
)

;; Order payments held in escrow
(define-map order-escrow
  uint
  uint
)

;; Events
(define-map order-events
  {order-id: uint, event-type: (string-ascii 20)}
  {timestamp-tx: uint, data: (string-ascii 256)}
)

;; Initialize contract with owner as first validator
(begin
  (map-set authorized-validators tx-sender {authorized: true, validator-type: "contract-owner"})
)

;; Helper function to get next transaction ID
(define-private (get-next-tx-id)
  (let ((next-id (+ (var-get tx-counter) u1)))
    (var-set tx-counter next-id)
    next-id
  )
)

;; Read-only functions

(define-read-only (get-order (order-id uint))
  (map-get? orders order-id)
)

(define-read-only (get-order-escrow (order-id uint))
  (map-get? order-escrow order-id)
)

(define-read-only (is-authorized-validator (validator principal))
  (match (map-get? authorized-validators validator)
    validator-info (get authorized validator-info)
    false
  )
)

(define-read-only (get-delivery-confirmation (order-id uint) (validator principal))
  (map-get? delivery-confirmations {order-id: order-id, validator: validator})
)

(define-read-only (get-contract-owner)
  (var-get contract-owner)
)

(define-read-only (get-order-count)
  (var-get order-counter)
)

;; Validator management functions

(define-public (add-validator (validator principal) (validator-type (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
    (ok (map-set authorized-validators validator {authorized: true, validator-type: validator-type}))
  )
)

(define-public (remove-validator (validator principal))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
    (ok (map-set authorized-validators validator {authorized: false, validator-type: ""}))
  )
)

;; Order creation function

(define-public (create-order (supplier principal) (amount uint) (description (string-ascii 256)))
  (let (
    (order-id (+ (var-get order-counter) u1))
    (current-tx (get-next-tx-id))
  )
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (>= (stx-get-balance tx-sender) amount) ERR-INSUFFICIENT-FUNDS)
    
    ;; Transfer payment to contract escrow
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Create order record
    (map-set orders order-id {
      buyer: tx-sender,
      supplier: supplier,
      amount: amount,
      status: STATUS-CREATED,
      created-tx: current-tx,
      shipped-tx: u0,
      delivered-tx: u0,
      confirmations: u0,
      confirmed-by: (list),
      payment-released: false,
      description: description
    })
    
    ;; Set escrow amount
    (map-set order-escrow order-id amount)
    
    ;; Record event
    (map-set order-events 
      {order-id: order-id, event-type: "created"}
      {timestamp-tx: current-tx, data: description}
    )
    
    ;; Update counter
    (var-set order-counter order-id)
    
    (ok order-id)
  )
)

;; Supplier confirms shipment

(define-public (confirm-shipment (order-id uint))
  (let (
    (order (unwrap! (map-get? orders order-id) ERR-ORDER-NOT-FOUND))
    (current-tx (get-next-tx-id))
  )
    (asserts! (is-eq tx-sender (get supplier order)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status order) STATUS-CREATED) ERR-INVALID-STATUS)
    
    (map-set orders order-id (merge order {
      status: STATUS-SHIPPED,
      shipped-tx: current-tx
    }))
    
    (map-set order-events 
      {order-id: order-id, event-type: "shipped"}
      {timestamp-tx: current-tx, data: "Order shipped by supplier"}
    )
    
    (ok true)
  )
)

;; Update order status (for tracking)

(define-public (update-order-status (order-id uint) (new-status uint))
  (let (
    (order (unwrap! (map-get? orders order-id) ERR-ORDER-NOT-FOUND))
  )
    (asserts! (or 
      (is-eq tx-sender (get supplier order))
      (is-authorized-validator tx-sender)
    ) ERR-NOT-AUTHORIZED)
    
    (asserts! (<= new-status STATUS-DELIVERED) ERR-INVALID-STATUS)
    
    (map-set orders order-id (merge order {status: new-status}))
    
    (ok true)
  )
)

;; Delivery confirmation by authorized validators

(define-public (confirm-delivery (order-id uint) (confirmation-data (string-ascii 256)))
  (let (
    (order (unwrap! (map-get? orders order-id) ERR-ORDER-NOT-FOUND))
    (current-confirmations (get confirmations order))
    (confirmed-list (get confirmed-by order))
    (current-tx (get-next-tx-id))
  )
    (asserts! (is-authorized-validator tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (>= (get status order) STATUS-SHIPPED) ERR-INVALID-STATUS)
    
    ;; Check if already confirmed by this validator
    (asserts! (is-none (map-get? delivery-confirmations {order-id: order-id, validator: tx-sender})) ERR-ALREADY-CONFIRMED)
    
    ;; Record confirmation
    (map-set delivery-confirmations 
      {order-id: order-id, validator: tx-sender}
      {confirmed: true, confirmation-tx: current-tx}
    )
    
    ;; Update order with new confirmation
    (let (
      (new-confirmations (+ current-confirmations u1))
      (new-confirmed-list (unwrap-panic (as-max-len? (append confirmed-list tx-sender) u10)))
    )
      (map-set orders order-id (merge order {
        status: STATUS-DELIVERED,
        delivered-tx: current-tx,
        confirmations: new-confirmations,
        confirmed-by: new-confirmed-list
      }))
      
      ;; Record event
      (map-set order-events 
        {order-id: order-id, event-type: "delivery-confirmed"}
        {timestamp-tx: current-tx, data: confirmation-data}
      )
      
      ;; Auto-release payment if enough confirmations
      (if (>= new-confirmations MIN-CONFIRMATIONS)
        (release-payment-internal order-id)
        (ok true)
      )
    )
  )
)

;; Internal payment release function

(define-private (release-payment-internal (order-id uint))
  (let (
    (order (unwrap! (map-get? orders order-id) ERR-ORDER-NOT-FOUND))
    (escrow-amount (unwrap! (map-get? order-escrow order-id) ERR-ORDER-NOT-FOUND))
  )
    (asserts! (not (get payment-released order)) ERR-ALREADY-CONFIRMED)
    (asserts! (>= (get confirmations order) MIN-CONFIRMATIONS) ERR-NOT-ENOUGH-CONFIRMATIONS)
    
    ;; Release payment to supplier
    (try! (as-contract (stx-transfer? escrow-amount tx-sender (get supplier order))))
    
    ;; Update order status
    (map-set orders order-id (merge order {
      status: STATUS-PAID,
      payment-released: true
    }))
    
    ;; Clear escrow
    (map-delete order-escrow order-id)
    
    ;; Record event
    (map-set order-events 
      {order-id: order-id, event-type: "payment-released"}
      {timestamp-tx: (get-next-tx-id), data: "Payment automatically released"}
    )
    
    (ok true)
  )
)

;; Manual payment release by buyer

(define-public (release-payment (order-id uint))
  (let (
    (order (unwrap! (map-get? orders order-id) ERR-ORDER-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get buyer order)) ERR-NOT-AUTHORIZED)
    (asserts! (>= (get status order) STATUS-DELIVERED) ERR-INVALID-STATUS)
    
    (try! (release-payment-internal order-id))
    (ok true)
  )
)

;; Dispute resolution - refund to buyer

(define-public (refund-order (order-id uint) (reason (string-ascii 256)))
  (let (
    (order (unwrap! (map-get? orders order-id) ERR-ORDER-NOT-FOUND))
    (escrow-amount (unwrap! (map-get? order-escrow order-id) ERR-ORDER-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
    (asserts! (not (get payment-released order)) ERR-ALREADY-CONFIRMED)
    
    ;; Refund to buyer
    (try! (as-contract (stx-transfer? escrow-amount tx-sender (get buyer order))))
    
    ;; Update order status
    (map-set orders order-id (merge order {
      status: STATUS-CANCELLED,
      payment-released: true
    }))
    
    ;; Clear escrow
    (map-delete order-escrow order-id)
    
    ;; Record event
    (map-set order-events 
      {order-id: order-id, event-type: "refunded"}
      {timestamp-tx: (get-next-tx-id), data: reason}
    )
    
    (ok true)
  )
)

;; Emergency functions

(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
    ;; Implementation would add pause functionality
    (ok true)
  )
)

(define-public (transfer-ownership (new-owner principal))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR-NOT-AUTHORIZED)
    (var-set contract-owner new-owner)
    (ok true)
  )
)

;; Batch confirmation for IoT devices or automated systems
(define-public (batch-confirm-deliveries (order-ids (list 10 uint)) (confirmation-data (string-ascii 256)))
  (begin
    (asserts! (is-authorized-validator tx-sender) ERR-NOT-AUTHORIZED)
    (ok (fold confirm-delivery-batch order-ids (list)))
  )
)

(define-private (confirm-delivery-batch (order-id uint) (acc (list 10 (response bool uint))))
  (match (confirm-delivery order-id "Batch confirmation")
    success (unwrap-panic (as-max-len? (append acc (ok true)) u10))
    error (unwrap-panic (as-max-len? (append acc (err error)) u10))
  )
)

;; Get order history/events

(define-read-only (get-order-event (order-id uint) (event-type (string-ascii 20)))
  (map-get? order-events {order-id: order-id, event-type: event-type})
)