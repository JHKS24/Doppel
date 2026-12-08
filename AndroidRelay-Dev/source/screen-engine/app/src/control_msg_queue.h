#ifndef SC_CONTROL_MSG_QUEUE_H
#define SC_CONTROL_MSG_QUEUE_H

#include "control_msg.h"
#include "util/vecdeque.h"

#define SC_CONTROL_MSG_QUEUE_LIMIT 60
#define SC_CONTROL_MSG_HARD_LIMIT 256

struct sc_control_msg_queue SC_VECDEQUE(struct sc_control_msg);
enum sc_control_queue_result { SC_CONTROL_ACCEPTED, SC_CONTROL_DROPPED, SC_CONTROL_OVERLOADED };

// Hover has no contact path to preserve. Reclaim an old non-contact sample
// before rejecting a key or button edge at the hard limit, even across barriers.
static inline bool
sc_control_msg_queue_evict_hover(struct sc_control_msg_queue *queue) {
    for (size_t i = 0; i < queue->size; ++i) {
        struct sc_control_msg *old = &queue->data[(queue->origin + i) % queue->cap];
        if (old->type != SC_CONTROL_MSG_TYPE_INJECT_TOUCH_EVENT
                || old->inject_touch_event.action != AMOTION_EVENT_ACTION_HOVER_MOVE) continue;
        for (size_t j = i; j + 1 < queue->size; ++j)
            queue->data[(queue->origin + j) % queue->cap] = queue->data[(queue->origin + j + 1) % queue->cap];
        --queue->size;
        return true;
    }
    return false;
}

// Replace only a compatible point in the same still-open motion run. Any edge,
// key, scroll or changed pointer state is an ordering boundary.
static inline bool
sc_control_msg_queue_evict_replaced_motion(struct sc_control_msg_queue *queue) {
    for (size_t n = queue->size; n > 1; --n) {
        size_t i = n - 2;
        struct sc_control_msg *old = &queue->data[(queue->origin + i) % queue->cap];
        struct sc_control_msg *next = &queue->data[(queue->origin + i + 1) % queue->cap];
        // A completed gesture is a barrier even if it contains many MOVEs.
        // Scroll contains delta, so a later scroll never replaces its value.
        if (next->type != SC_CONTROL_MSG_TYPE_INJECT_TOUCH_EVENT || !sc_control_msg_is_droppable(next)
                || old->type != SC_CONTROL_MSG_TYPE_INJECT_TOUCH_EVENT || !sc_control_msg_is_droppable(old)) return false;
        if (!sc_control_msg_can_coalesce(old, next)) continue;
        for (size_t j = i; j + 1 < queue->size; ++j)
            queue->data[(queue->origin + j) % queue->cap] = queue->data[(queue->origin + j + 1) % queue->cap];
        --queue->size;
        return true;
    }
    return false;
}

static inline bool
sc_control_msg_queue_replace_motion(struct sc_control_msg_queue *queue,
                                    const struct sc_control_msg *msg) {
    if (msg->type != SC_CONTROL_MSG_TYPE_INJECT_TOUCH_EVENT
            || !sc_control_msg_is_droppable(msg)) return false;
    for (size_t n = queue->size; n; --n) {
        size_t i = n - 1, index = (queue->origin + i) % queue->cap;
        struct sc_control_msg *old = &queue->data[index];
        if (old->type != SC_CONTROL_MSG_TYPE_INJECT_TOUCH_EVENT
                || !sc_control_msg_is_droppable(old)) return false;
        if (old->inject_touch_event.pointer_id != msg->inject_touch_event.pointer_id) continue;
        if (!sc_control_msg_can_coalesce(old, msg)) return false;
        for (size_t j = i; j + 1 < queue->size; ++j)
            queue->data[(queue->origin + j) % queue->cap] = queue->data[(queue->origin + j + 1) % queue->cap];
        queue->data[(queue->origin + queue->size - 1) % queue->cap] = *msg;
        return true;
    }
    return false;
}

static inline enum sc_control_queue_result
sc_control_msg_queue_push(struct sc_control_msg_queue *queue,
                          const struct sc_control_msg *msg, bool resize_pending) {
    size_t size = sc_vecdeque_size(queue);
    if (size && !resize_pending) {
        struct sc_control_msg *tail = &queue->data[(queue->origin + size - 1) % queue->cap];
        if (sc_control_msg_can_coalesce(tail, msg)) {
            if (msg->type == SC_CONTROL_MSG_TYPE_INJECT_SCROLL_EVENT) {
                // One wire event holds at most 16 units per axis. Bound stale
                // scroll intent while retaining fractional motion and order.
                tail->inject_scroll_event.hscroll = CLAMP(tail->inject_scroll_event.hscroll + msg->inject_scroll_event.hscroll, -16.f, 16.f);
                tail->inject_scroll_event.vscroll = CLAMP(tail->inject_scroll_event.vscroll + msg->inject_scroll_event.vscroll, -16.f, 16.f);
            } else {
                *tail = *msg;
            }
            return SC_CONTROL_ACCEPTED;
        }
    }
    if (size >= SC_CONTROL_MSG_QUEUE_LIMIT && !resize_pending
            && sc_control_msg_queue_replace_motion(queue, msg)) return SC_CONTROL_ACCEPTED;
    // A queued MOVE may be the sole path between a completed DOWN and UP.
    // Unrelated future motion must never turn that drag into a tap. Only the
    // replacements within the same open motion run can discard a contact sample.
    bool transient = msg->type == SC_CONTROL_MSG_TYPE_INJECT_SCROLL_EVENT
        || (msg->type == SC_CONTROL_MSG_TYPE_INJECT_TOUCH_EVENT
            && msg->inject_touch_event.action == AMOTION_EVENT_ACTION_HOVER_MOVE);
    if (size >= SC_CONTROL_MSG_QUEUE_LIMIT && transient) return SC_CONTROL_DROPPED;
    if (size >= SC_CONTROL_MSG_HARD_LIMIT
            && !sc_control_msg_queue_evict_hover(queue)
            && (resize_pending || !sc_control_msg_queue_evict_replaced_motion(queue))) return SC_CONTROL_OVERLOADED;
    if (!sc_vecdeque_push(queue, *msg)) {
        return SC_CONTROL_OVERLOADED;
    }
    return SC_CONTROL_ACCEPTED;
}

#endif
