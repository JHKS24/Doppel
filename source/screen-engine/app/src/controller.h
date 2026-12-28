#ifndef SC_CONTROLLER_H
#define SC_CONTROLLER_H

#include "common.h"

#include <stdatomic.h>
#include <stdbool.h>

#include "control_msg_queue.h"
#include "receiver.h"
#include "util/acksync.h"
#include "util/net.h"
#include "util/thread.h"
#include "util/vecdeque.h"

struct sc_controller {
    sc_socket control_socket;
    sc_thread thread;
    sc_mutex mutex;
    sc_cond msg_cond;
    bool stopped;
    struct sc_unlock_state unlock;
    struct sc_unlock_presentation unlock_presentation;
    struct sc_unlock_packet unlock_pending_end;
    bool unlock_output_ready;
    bool unlock_output_failed;
    unsigned user_touches;
    uint32_t user_input_epoch;
    unsigned unlock_releases;
    atomic_bool unlock_shortcut;

    struct sc_control_msg_queue queue;

    // The RESIZE_DISPLAY control message is never enqueued, it has top priority
    // and a new request overwrites any previous one
    struct {
        // enabled if width != 0
        uint16_t width;
        uint16_t height;
    } resize_display;

    struct sc_receiver receiver;

    const struct sc_controller_callbacks *cbs;
    void *cbs_userdata;
};

struct sc_controller_callbacks {
    void (*on_ended)(struct sc_controller *controller, bool error,
                     void *userdata);
};

bool
sc_controller_init(struct sc_controller *controller, sc_socket control_socket,
                   const struct sc_controller_callbacks *cbs,
                   void *cbs_userdata);

void
sc_controller_configure(struct sc_controller *controller,
                        struct sc_acksync *acksync,
                        struct sc_uhid_devices *uhid_devices);

void
sc_controller_destroy(struct sc_controller *controller);

bool
sc_controller_start(struct sc_controller *controller);

void
sc_controller_stop(struct sc_controller *controller);

void
sc_controller_join(struct sc_controller *controller);

bool
sc_controller_push_msg(struct sc_controller *controller,
                       const struct sc_control_msg *msg);

void
sc_controller_resize_display(struct sc_controller *controller,
                             uint16_t width, uint16_t height);

#ifdef __APPLE__
struct sc_relay_commands {
    struct sc_controller *controller;
    sc_thread worker;
    atomic_bool stopped;
};

bool sc_relay_commands_start(struct sc_relay_commands *reader, struct sc_controller *controller);
void sc_relay_commands_stop(struct sc_relay_commands *reader);
void sc_controller_private_output_init(void);
#endif

void sc_controller_unlock_request_record(struct sc_controller *, bool pocket);
void sc_controller_unlock_request_stop(struct sc_controller *, bool cancel);
struct sc_unlock_presentation sc_controller_unlock_presentation(struct sc_controller *);

void sc_controller_unlock_command(struct sc_controller *, const struct sc_unlock_packet *, struct sc_size);
void sc_controller_unlock_geometry(struct sc_controller *, struct sc_size);
void sc_controller_unlock_user_input(struct sc_controller *);
void sc_controller_unlock_unavailable(struct sc_controller *);

#endif
