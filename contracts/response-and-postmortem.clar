;; response-and-postmortem.clar
;; On-call rotation, runbooks, timeline/RCA synthesis
;; Incident response and learning system

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-INCIDENT-NOT-FOUND (err u201))
(define-constant ERR-RUNBOOK-NOT-FOUND (err u202))
(define-constant ERR-INVALID-STATUS (err u203))
(define-constant ERR-ONCALL-NOT-FOUND (err u204))

;; Incident status
(define-constant STATUS-INVESTIGATING u1)
(define-constant STATUS-IDENTIFIED u2)
(define-constant STATUS-MITIGATING u3)
(define-constant STATUS-RESOLVED u4)
(define-constant STATUS-POSTMORTEM u5)

;; Data Variables
(define-data-var incident-nonce uint u0)
(define-data-var runbook-nonce uint u0)
(define-data-var oncall-nonce uint u0)

;; Data Maps

;; Incidents
(define-map incidents
    { incident-id: uint, team: principal }
    {
        title: (string-ascii 100),
        severity: uint,
        status: uint,
        detected-at: uint,
        acknowledged-at: (optional uint),
        resolved-at: (optional uint),
        responder: (optional principal),
        affected-service: (string-ascii 50),
        impact-description: (string-ascii 200)
    }
)

;; Incident timeline events
(define-map timeline-events
    { incident-id: uint, event-id: uint, team: principal }
    {
        event-type: (string-ascii 30),
        description: (string-ascii 200),
        actor: principal,
        timestamp: uint
    }
)

;; Root Cause Analysis
(define-map root-cause-analysis
    { incident-id: uint, team: principal }
    {
        root-cause: (string-ascii 300),
        contributing-factors: (string-ascii 300),
        impact-summary: (string-ascii 200),
        lessons-learned: (string-ascii 300),
        action-items-count: uint,
        completed-at: uint
    }
)

;; Action items from postmortems
(define-map action-items
    { incident-id: uint, item-id: uint, team: principal }
    {
        description: (string-ascii 200),
        assigned-to: principal,
        priority: uint,
        completed: bool,
        due-date: uint
    }
)

;; Runbooks
(define-map runbooks
    { runbook-id: uint, team: principal }
    {
        title: (string-ascii 100),
        service-name: (string-ascii 50),
        problem-description: (string-ascii 200),
        steps: (string-ascii 500),
        escalation-contact: principal,
        last-updated: uint,
        use-count: uint
    }
)

;; On-call rotation schedule
(define-map oncall-schedule
    { schedule-id: uint, team: principal }
    {
        primary: principal,
        secondary: principal,
        start-block: uint,
        end-block: uint,
        is-active: bool
    }
)

;; Responder stats
(define-map responder-stats
    { responder: principal, team: principal }
    {
        incidents-handled: uint,
        avg-response-time: uint,
        avg-resolution-time: uint,
        current-oncall: bool
    }
)

;; Read-only functions

(define-read-only (get-incident (incident-id uint) (team principal))
    (map-get? incidents { incident-id: incident-id, team: team })
)

(define-read-only (get-timeline-event (incident-id uint) (event-id uint) (team principal))
    (map-get? timeline-events { incident-id: incident-id, event-id: event-id, team: team })
)

(define-read-only (get-rca (incident-id uint) (team principal))
    (map-get? root-cause-analysis { incident-id: incident-id, team: team })
)

(define-read-only (get-action-item (incident-id uint) (item-id uint) (team principal))
    (map-get? action-items { incident-id: incident-id, item-id: item-id, team: team })
)

(define-read-only (get-runbook (runbook-id uint) (team principal))
    (map-get? runbooks { runbook-id: runbook-id, team: team })
)

(define-read-only (get-oncall-schedule (schedule-id uint) (team principal))
    (map-get? oncall-schedule { schedule-id: schedule-id, team: team })
)

(define-read-only (get-responder-stats (responder principal) (team principal))
    (map-get? responder-stats { responder: responder, team: team })
)

(define-read-only (get-incident-count)
    (ok (var-get incident-nonce))
)

;; Find current on-call responder
(define-read-only (get-current-oncall (team principal))
    (let
        (
            (schedule-id u0)  ;; Simplified: would iterate in production
        )
        (match (get-oncall-schedule schedule-id team)
            schedule
                (if (and 
                    (get is-active schedule)
                    (>= stacks-block-height (get start-block schedule))
                    (<= stacks-block-height (get end-block schedule))
                )
                    (ok (some (get primary schedule)))
                    (ok none)
                )
            (ok none)
        )
    )
)

;; Public functions

;; Create incident
(define-public (create-incident
    (title (string-ascii 100))
    (severity uint)
    (affected-service (string-ascii 50))
    (impact-description (string-ascii 200))
)
    (let
        (
            (new-incident-id (var-get incident-nonce))
            (team tx-sender)
        )
        (map-set incidents
            { incident-id: new-incident-id, team: team }
            {
                title: title,
                severity: severity,
                status: STATUS-INVESTIGATING,
                detected-at: stacks-block-height,
                acknowledged-at: none,
                resolved-at: none,
                responder: none,
                affected-service: affected-service,
                impact-description: impact-description
            }
        )
        
        ;; Add initial timeline event
        (map-set timeline-events
            { incident-id: new-incident-id, event-id: u0, team: team }
            {
                event-type: "incident-created",
                description: title,
                actor: tx-sender,
                timestamp: stacks-block-height
            }
        )
        
        (var-set incident-nonce (+ new-incident-id u1))
        (ok new-incident-id)
    )
)

;; Assign responder
(define-public (assign-responder (incident-id uint) (responder principal))
    (let
        (
            (team tx-sender)
            (incident-data (unwrap! (get-incident incident-id team) ERR-INCIDENT-NOT-FOUND))
        )
        (map-set incidents
            { incident-id: incident-id, team: team }
            (merge incident-data {
                responder: (some responder),
                acknowledged-at: (some stacks-block-height)
            })
        )
        
        ;; Update responder stats
        (match (get-responder-stats responder team)
            stats
                (map-set responder-stats
                    { responder: responder, team: team }
                    (merge stats {
                        incidents-handled: (+ (get incidents-handled stats) u1)
                    })
                )
            (map-set responder-stats
                { responder: responder, team: team }
                {
                    incidents-handled: u1,
                    avg-response-time: u0,
                    avg-resolution-time: u0,
                    current-oncall: false
                }
            )
        )
        
        (ok true)
    )
)

;; Add timeline event
(define-public (add-timeline-event
    (incident-id uint)
    (event-id uint)
    (event-type (string-ascii 30))
    (description (string-ascii 200))
)
    (let
        (
            (team tx-sender)
        )
        ;; Verify incident exists
        (asserts! (is-some (get-incident incident-id team)) ERR-INCIDENT-NOT-FOUND)
        
        (map-set timeline-events
            { incident-id: incident-id, event-id: event-id, team: team }
            {
                event-type: event-type,
                description: description,
                actor: tx-sender,
                timestamp: stacks-block-height
            }
        )
        (ok true)
    )
)

;; Update incident status
(define-public (update-incident-status (incident-id uint) (new-status uint))
    (let
        (
            (team tx-sender)
            (incident-data (unwrap! (get-incident incident-id team) ERR-INCIDENT-NOT-FOUND))
        )
        (asserts! (<= new-status u5) ERR-INVALID-STATUS)
        
        (map-set incidents
            { incident-id: incident-id, team: team }
            (merge incident-data {
                status: new-status,
                resolved-at: (if (is-eq new-status STATUS-RESOLVED)
                    (some stacks-block-height)
                    (get resolved-at incident-data)
                )
            })
        )
        (ok true)
    )
)

;; Create root cause analysis
(define-public (create-rca
    (incident-id uint)
    (root-cause (string-ascii 300))
    (contributing-factors (string-ascii 300))
    (impact-summary (string-ascii 200))
    (lessons-learned (string-ascii 300))
    (action-items-count uint)
)
    (let
        (
            (team tx-sender)
        )
        ;; Verify incident exists
        (asserts! (is-some (get-incident incident-id team)) ERR-INCIDENT-NOT-FOUND)
        
        (map-set root-cause-analysis
            { incident-id: incident-id, team: team }
            {
                root-cause: root-cause,
                contributing-factors: contributing-factors,
                impact-summary: impact-summary,
                lessons-learned: lessons-learned,
                action-items-count: action-items-count,
                completed-at: stacks-block-height
            }
        )
        
        ;; Update incident status to postmortem
        (try! (update-incident-status incident-id STATUS-POSTMORTEM))
        
        (ok true)
    )
)

;; Add action item
(define-public (add-action-item
    (incident-id uint)
    (item-id uint)
    (description (string-ascii 200))
    (assigned-to principal)
    (priority uint)
    (due-date uint)
)
    (let
        (
            (team tx-sender)
        )
        ;; Verify incident exists
        (asserts! (is-some (get-incident incident-id team)) ERR-INCIDENT-NOT-FOUND)
        
        (map-set action-items
            { incident-id: incident-id, item-id: item-id, team: team }
            {
                description: description,
                assigned-to: assigned-to,
                priority: priority,
                completed: false,
                due-date: due-date
            }
        )
        (ok true)
    )
)

;; Create runbook
(define-public (create-runbook
    (title (string-ascii 100))
    (service-name (string-ascii 50))
    (problem-description (string-ascii 200))
    (steps (string-ascii 500))
    (escalation-contact principal)
)
    (let
        (
            (new-runbook-id (var-get runbook-nonce))
            (team tx-sender)
        )
        (map-set runbooks
            { runbook-id: new-runbook-id, team: team }
            {
                title: title,
                service-name: service-name,
                problem-description: problem-description,
                steps: steps,
                escalation-contact: escalation-contact,
                last-updated: stacks-block-height,
                use-count: u0
            }
        )
        
        (var-set runbook-nonce (+ new-runbook-id u1))
        (ok new-runbook-id)
    )
)

;; Use runbook (increment counter)
(define-public (use-runbook (runbook-id uint))
    (let
        (
            (team tx-sender)
            (runbook-data (unwrap! (get-runbook runbook-id team) ERR-RUNBOOK-NOT-FOUND))
        )
        (map-set runbooks
            { runbook-id: runbook-id, team: team }
            (merge runbook-data {
                use-count: (+ (get use-count runbook-data) u1)
            })
        )
        (ok true)
    )
)

;; Create on-call schedule
(define-public (create-oncall-schedule
    (primary principal)
    (secondary principal)
    (duration-blocks uint)
)
    (let
        (
            (new-schedule-id (var-get oncall-nonce))
            (team tx-sender)
            (start stacks-block-height)
            (end (+ start duration-blocks))
        )
        (map-set oncall-schedule
            { schedule-id: new-schedule-id, team: team }
            {
                primary: primary,
                secondary: secondary,
                start-block: start,
                end-block: end,
                is-active: true
            }
        )
        
        ;; Update responder stats
        (match (get-responder-stats primary team)
            stats
                (map-set responder-stats
                    { responder: primary, team: team }
                    (merge stats { current-oncall: true })
                )
            (map-set responder-stats
                { responder: primary, team: team }
                {
                    incidents-handled: u0,
                    avg-response-time: u0,
                    avg-resolution-time: u0,
                    current-oncall: true
                }
            )
        )
        
        (var-set oncall-nonce (+ new-schedule-id u1))
        (ok new-schedule-id)
    )
)

;; Initialize contract
(begin
    (var-set incident-nonce u0)
    (var-set runbook-nonce u0)
    (var-set oncall-nonce u0)
)

;; title: response-and-postmortem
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

