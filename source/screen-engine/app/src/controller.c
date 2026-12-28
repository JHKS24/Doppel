#include "controller.h"

#include <assert.h>
#include <stdlib.h>
#include <string.h>
#ifdef __APPLE__
# include <errno.h>
# include <fcntl.h>
# include <poll.h>
# include <sys/resource.h>
# include <unistd.h>
# include "events.h"
# include "util/relay_command.h"
#endif

#include <SDL3/SDL_keyboard.h>

#include "hid/hid_keyboard.h"
#include "util/log.h"
#include "util/tick.h"

static bool unlock_message(const struct sc_unlock_packet *p, struct sc_control_msg *msg) {
    if (p->action == SC_UNLOCK_TEXT) {
        *msg = (struct sc_control_msg){.type=SC_CONTROL_MSG_TYPE_INJECT_TEXT, .inject_text={.text=malloc(5)}};
        if (!msg->inject_text.text) return false;
        sc_unlock_utf8(p->x, msg->inject_text.text);
    } else if (p->action >= SC_UNLOCK_KEY_DOWN) {
        *msg = (struct sc_control_msg){.type=SC_CONTROL_MSG_TYPE_INJECT_KEYCODE,
            .inject_keycode={.action=p->action==SC_UNLOCK_KEY_UP ? AKEY_EVENT_ACTION_UP : AKEY_EVENT_ACTION_DOWN,
                .keycode=sc_unlock_keycode(p->x),.repeat=p->y >> 8,.metastate=sc_unlock_metastate(p->x, p->y & 0xff)}};
    } else {
        *msg = (struct sc_control_msg){.type=SC_CONTROL_MSG_TYPE_INJECT_TOUCH_EVENT,
            .inject_touch_event={.action=p->action,.pointer_id=SC_POINTER_ID_GENERIC_FINGER,
                .pressure=p->action==SC_UNLOCK_TOUCH_DOWN || p->action==SC_UNLOCK_TOUCH_MOVE ? 1.f : 0.f,
                .position={.screen_size={p->width,p->height},.point={(int32_t)p->x,(int32_t)p->y}}}};
    }
    return true;
}

#ifdef __APPLE__
static bool unlock_user_press(const struct sc_control_msg *msg) {
    switch (msg->type) {
        case SC_CONTROL_MSG_TYPE_INJECT_TOUCH_EVENT:
            return msg->inject_touch_event.action != AMOTION_EVENT_ACTION_HOVER_MOVE
                && msg->inject_touch_event.action != AMOTION_EVENT_ACTION_UP
                && msg->inject_touch_event.action != AMOTION_EVENT_ACTION_CANCEL;
        case SC_CONTROL_MSG_TYPE_INJECT_KEYCODE:
            return msg->inject_keycode.action == AKEY_EVENT_ACTION_DOWN;
        case SC_CONTROL_MSG_TYPE_BACK_OR_SCREEN_ON:
            return msg->back_or_screen_on.action == AKEY_EVENT_ACTION_DOWN;
        case SC_CONTROL_MSG_TYPE_UHID_INPUT:
            return msg->uhid_input.id != SC_HID_ID_KEYBOARD
                || (msg->uhid_input.key_usage && msg->uhid_input.key_down);
        case SC_CONTROL_MSG_TYPE_UHID_CREATE:
        case SC_CONTROL_MSG_TYPE_UHID_DESTROY:
        case SC_CONTROL_MSG_TYPE_RESET_VIDEO:
        case SC_CONTROL_MSG_TYPE_SET_VIDEO_PAUSED:
        case SC_CONTROL_MSG_TYPE_UNLOCK_STEP:
            return false;
        default:
            return true;
    }
}
static bool unlock_hover(const struct sc_control_msg *msg) {
    return msg->type == SC_CONTROL_MSG_TYPE_INJECT_TOUCH_EVENT
        && msg->inject_touch_event.action == AMOTION_EVENT_ACTION_HOVER_MOVE;
}
static int unlock_output = -1;
void sc_controller_private_output_init(void) {
    const char *owned=getenv("ANDROID_RELAY_COMMANDS");
    if (!owned || strcmp(owned,"1")) return;
    struct rlimit core={0,0};
    if (setrlimit(RLIMIT_CORE,&core)<0) {close(STDOUT_FILENO);return;}
    int fd=fcntl(STDOUT_FILENO,F_DUPFD_CLOEXEC,3);
    if (fd<0) {close(STDOUT_FILENO);return;}
    int flags=fcntl(fd,F_GETFL);
    if (flags<0 || fcntl(fd,F_SETFL,flags|O_NONBLOCK)<0 || fcntl(fd,F_SETNOSIGPIPE,1)<0
        || dup2(STDERR_FILENO,STDOUT_FILENO)<0) {close(fd);close(STDOUT_FILENO);return;}
    unlock_output=fd;
}
static bool unlock_emit(struct sc_controller *c, struct sc_unlock_packet p) {
    if (!c->unlock_output_ready || c->unlock_output_failed) return false;
    uint8_t bytes[SC_UNLOCK_PACKET_SIZE]; sc_unlock_encode(&p, bytes);
    ssize_t n;
    do { n = write(unlock_output, bytes, sizeof(bytes)); } while (n < 0 && errno == EINTR);
    sc_unlock_wipe(bytes, sizeof(bytes));
    if (n != SC_UNLOCK_PACKET_SIZE) {
        c->unlock_presentation.activity=3;
        c->unlock_presentation.step_count=0;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            if (p.op == SC_UNLOCK_RECORDED || p.op == SC_UNLOCK_ENDED) c->unlock_pending_end=p;
        } else {
            c->unlock_output_failed=true;
            c->unlock_presentation.can_record=false;
            sc_unlock_wipe(&c->unlock_pending_end,sizeof(c->unlock_pending_end));
            close(unlock_output); unlock_output=-1;
        }
        sc_unlock_wipe(&p,sizeof(p));
        return false;
    }
    sc_unlock_wipe(&p,sizeof(p));
    return true;
}
static void unlock_flush_end(struct sc_controller *c) {
    if (c->unlock_pending_end.op && unlock_emit(c,c->unlock_pending_end))
        sc_unlock_wipe(&c->unlock_pending_end,sizeof(c->unlock_pending_end));
}
static void unlock_release(struct sc_controller *c, struct sc_unlock_packet p) {
    p.op=SC_UNLOCK_END;
    struct sc_control_msg msg={.type=SC_CONTROL_MSG_TYPE_UNLOCK_STEP,.unlock=p};
    if (sc_control_msg_queue_push(&c->queue,&msg,false) != SC_CONTROL_ACCEPTED) c->stopped=true;
    else ++c->unlock_releases;
    sc_cond_signal(&c->msg_cond);
    sc_unlock_wipe(&msg,sizeof(msg)); sc_unlock_wipe(&p,sizeof(p));
}
static void unlock_finish(struct sc_controller *c, uint8_t reason) {
    struct sc_unlock_state old = c->unlock;
    if (!old.mode) return;
    sc_unlock_wipe(&c->unlock, sizeof(c->unlock));
    if (old.mode == SC_UNLOCK_REPLAY && (old.down || old.sent < old.touch_sequence))
        unlock_release(c,(struct sc_unlock_packet){.action=SC_UNLOCK_TOUCH_CANCEL,.width=old.width,.height=old.height,.x=old.x,.y=old.y});
    for (unsigned i=0;old.mode==SC_UNLOCK_REPLAY && i<SC_UNLOCK_KEY_LIMIT;++i)
        if (sc_unlock_key_held(old.keys,i) || sc_unlock_key_held(old.pressed,i))
            unlock_release(c,(struct sc_unlock_packet){.action=SC_UNLOCK_KEY_UP,.x=sc_unlock_key_code(i)});
    unlock_emit(c,(struct sc_unlock_packet){.op=old.mode==SC_UNLOCK_RECORD ? SC_UNLOCK_RECORDED : SC_UNLOCK_ENDED,
        .token=old.token,.reason=reason,.sequence=old.sequence});
    sc_unlock_wipe(&old,sizeof(old));
}
static bool unlock_record_step(struct sc_controller *c, uint8_t action, uint32_t x, uint32_t y, struct sc_size size) {
    uint64_t now=sc_tick_now();
    if (sc_unlock_expired(&c->unlock,now)) {unlock_finish(c,SC_UNLOCK_TIMEOUT);return false;}
    if (!c->unlock.sequence) c->unlock.first_input=now;
    struct sc_unlock_packet packet={.op=SC_UNLOCK_EVENT,.token=c->unlock.token,
        .sequence=c->unlock.sequence+1,.action=action,.width=size.width,.height=size.height,
        .x=x,.y=y,.elapsed_us=now-c->unlock.first_input};
    bool recorded=false;
    if (!sc_unlock_step(&c->unlock,&packet)) unlock_finish(c,SC_UNLOCK_INVALID);
    else if (!unlock_emit(c,packet)) unlock_finish(c,SC_UNLOCK_IO);
    else recorded=true;
    sc_unlock_wipe(&packet,sizeof(packet));
    return recorded;
}
static bool unlock_command_held(void) { return SDL_GetModState() & SDL_KMOD_GUI; }
static void unlock_record_key(struct sc_controller *c, uint32_t code, uint8_t modifiers, uint32_t repeat, bool down) {
    const struct sc_size none={0,0};
    if (code==SC_UNLOCK_CAPS_LOCK || code==SC_UNLOCK_NUM_LOCK || code==SC_UNLOCK_SCROLL_LOCK) return;
    if (down && atomic_load(&c->unlock_shortcut)) return;
    int index=sc_unlock_key_index(code);
    if (index<0) {
        if (down && !unlock_command_held()) unlock_finish(c,SC_UNLOCK_UNSUPPORTED);
        return;
    }
    modifiers&=0x77;
    bool held=sc_unlock_key_held(c->unlock.keys,index);
    if (held && !(down && repeat) && !unlock_record_step(c,SC_UNLOCK_KEY_UP,code,modifiers,none)) return;
    if (down && (held || !repeat))
        unlock_record_step(c,SC_UNLOCK_KEY_DOWN,code,modifiers | (MIN(repeat,10000) << 8),none);
}
static void unlock_record_text(struct sc_controller *c, const char *text) {
    while (*text && c->unlock.mode==SC_UNLOCK_RECORD) {
        uint32_t value=sc_unlock_next_scalar(&text), code=0;
        uint8_t modifiers=0;
        if (!value) unlock_finish(c,SC_UNLOCK_INVALID);
        else if (sc_unlock_ascii(value,&code,&modifiers) && !sc_unlock_key_held(c->unlock.keys,code)) {
            unlock_record_key(c,code,modifiers,0,true);
            if (c->unlock.mode==SC_UNLOCK_RECORD) unlock_record_key(c,code,modifiers,0,false);
        } else unlock_record_step(c,SC_UNLOCK_TEXT,value,0,(struct sc_size){0,0});
        sc_unlock_wipe(&value,sizeof(value)); sc_unlock_wipe(&code,sizeof(code));
    }
}
static void unlock_record_event(struct sc_controller *c, const struct sc_control_msg *msg) {
    if (c->unlock.mode != SC_UNLOCK_RECORD) return;
    const struct sc_size none={0,0};
    bool shortcut=atomic_load(&c->unlock_shortcut);
    if (msg->type==SC_CONTROL_MSG_TYPE_UHID_INPUT && msg->uhid_input.id==SC_HID_ID_KEYBOARD) {
        uint32_t code=msg->uhid_input.key_usage;
        if (code) unlock_record_key(c,code,sc_unlock_caps(code,msg->uhid_input.data[0],msg->uhid_input.key_caps),
            0,msg->uhid_input.key_down);
        return;
    }
    if (msg->type==SC_CONTROL_MSG_TYPE_INJECT_KEYCODE) {
        uint32_t code=sc_unlock_code(msg->inject_keycode.keycode), meta=msg->inject_keycode.metastate;
        bool down=msg->inject_keycode.action==AKEY_EVENT_ACTION_DOWN;
        if (!sc_unlock_is_tap(code)) unlock_record_key(c,code,
            sc_unlock_caps(code,sc_unlock_modifiers(meta),meta & AMETA_CAPS_LOCK_ON),msg->inject_keycode.repeat,down);
        else if (down && !shortcut && !unlock_command_held()) unlock_record_step(c,SC_UNLOCK_KEY_TAP,code,0,none);
        return;
    }
    if (msg->type!=SC_CONTROL_MSG_TYPE_INJECT_TOUCH_EVENT) {
        if (shortcut || !unlock_user_press(msg)) return;
        if (msg->type==SC_CONTROL_MSG_TYPE_INJECT_TEXT) unlock_record_text(c,msg->inject_text.text);
        else if (msg->type==SC_CONTROL_MSG_TYPE_BACK_OR_SCREEN_ON) unlock_record_step(c,SC_UNLOCK_KEY_TAP,SC_UNLOCK_BACK,0,none);
        else if (msg->type==SC_CONTROL_MSG_TYPE_INJECT_SCROLL_EVENT || !unlock_command_held()) unlock_finish(c,SC_UNLOCK_UNSUPPORTED);
        return;
    }
    const __typeof__(msg->inject_touch_event) *touch=&msg->inject_touch_event;
    if (unlock_hover(msg)) return;
    if ((touch->pointer_id!=SC_POINTER_ID_MOUSE && touch->pointer_id!=SC_POINTER_ID_GENERIC_FINGER)
        || ((touch->buttons | touch->action_button) & ~AMOTION_EVENT_BUTTON_PRIMARY)) {
        unlock_finish(c,SC_UNLOCK_UNSUPPORTED); return;
    }
    if (!sc_unlock_same_size(&c->unlock,touch->position.screen_size.width,touch->position.screen_size.height)) {
        unlock_finish(c,SC_UNLOCK_GEOMETRY); return;
    }
    for (unsigned i=0;touch->action==AMOTION_EVENT_ACTION_CANCEL && i<SC_UNLOCK_KEY_LIMIT;++i)
        if (sc_unlock_key_held(c->unlock.keys,i)) unlock_record_key(c,sc_unlock_key_code(i),0,0,false);
    if (c->unlock.mode==SC_UNLOCK_RECORD) unlock_record_step(c,touch->action,
        touch->position.point.x,touch->position.point.y,touch->position.screen_size);
}
static bool unlock_press_queued(struct sc_controller *c) {
    for (size_t i=0;i<c->queue.size;++i)
        if (unlock_user_press(&c->queue.data[(c->queue.origin+i)%c->queue.cap])) return true;
    return false;
}
#endif

struct sc_unlock_presentation sc_controller_unlock_presentation(struct sc_controller *c) {
    sc_mutex_lock(&c->mutex); struct sc_unlock_presentation p=c->unlock_presentation;
    sc_mutex_unlock(&c->mutex); return p;
}
void sc_controller_unlock_request_record(struct sc_controller *c, bool pocket) {
#ifdef __APPLE__
    sc_mutex_lock(&c->mutex);
    unlock_flush_end(c);
    if (!c->unlock.mode && !c->unlock_pending_end.op && c->unlock_presentation.can_record) {
        sc_control_msg_protect_unlock();
        unlock_emit(c,(struct sc_unlock_packet){.op=SC_UNLOCK_RECORD_REQUESTED,.token=1,.action=pocket ? 1 : 0});
    }
    sc_mutex_unlock(&c->mutex);
#else
    (void)c;(void)pocket;
#endif
}
void sc_controller_unlock_request_stop(struct sc_controller *c, bool cancel) {
#ifdef __APPLE__
    sc_mutex_lock(&c->mutex);
    unlock_finish(c,cancel || c->unlock.mode==SC_UNLOCK_REPLAY ? SC_UNLOCK_CANCELLED : SC_UNLOCK_OK);
    sc_mutex_unlock(&c->mutex);
#else
    (void)c;(void)cancel;
#endif
}
void sc_controller_unlock_user_input(struct sc_controller *c) {
#ifdef __APPLE__
    sc_mutex_lock(&c->mutex);
    if (c->user_input_epoch < UINT32_MAX) ++c->user_input_epoch;
    if (c->unlock.mode==SC_UNLOCK_REPLAY) unlock_finish(c,SC_UNLOCK_USER);
    sc_mutex_unlock(&c->mutex);
#else
    (void)c;
#endif
}
void sc_controller_unlock_unavailable(struct sc_controller *c) {
#ifdef __APPLE__
    sc_mutex_lock(&c->mutex);
    unlock_finish(c,SC_UNLOCK_IO);
    c->unlock_output_failed=true;
    c->unlock_presentation=(struct sc_unlock_presentation){.activity=3};
    sc_unlock_wipe(&c->unlock_pending_end,sizeof(c->unlock_pending_end));
    if (unlock_output>=0) {close(unlock_output);unlock_output=-1;}
    sc_mutex_unlock(&c->mutex);
#else
    (void)c;
#endif
}
void sc_controller_unlock_geometry(struct sc_controller *c, struct sc_size size) {
#ifdef __APPLE__
    sc_mutex_lock(&c->mutex);
    if (c->unlock.mode && c->unlock.width && (c->unlock.mode==SC_UNLOCK_REPLAY || c->unlock.touch_sequence)
        && !sc_unlock_same_size(&c->unlock,size.width,size.height)) unlock_finish(c,SC_UNLOCK_GEOMETRY);
    sc_mutex_unlock(&c->mutex);
#else
    (void)c;(void)size;
#endif
}
void sc_controller_unlock_command(struct sc_controller *c, const struct sc_unlock_packet *p, struct sc_size size) {
#ifdef __APPLE__
    sc_mutex_lock(&c->mutex);
    unlock_flush_end(c);
    if (c->stopped || !c->unlock_output_ready || c->unlock_output_failed) goto end;
    if (c->unlock_pending_end.op) goto end;
    if (sc_unlock_expired(&c->unlock,sc_tick_now())) unlock_finish(c,SC_UNLOCK_TIMEOUT);
    if (p->op==SC_UNLOCK_STATUS) {
        if (p->token==1 && p->elapsed_us<=7 && p->width<=1 && !p->height && !p->x && !p->y && p->sequence<=4096)
            c->unlock_presentation=(struct sc_unlock_presentation){.activity=p->elapsed_us,.can_record=p->width,.step_count=p->sequence};
    } else if (p->op==SC_UNLOCK_PROBE) {
        unlock_emit(c,(struct sc_unlock_packet){.op=SC_UNLOCK_READY,.token=p->token,.width=size.width,.height=size.height,.elapsed_us=c->user_input_epoch});
    } else if (p->op==SC_UNLOCK_RECORD || p->op==SC_UNLOCK_REPLAY) {
        sc_control_msg_protect_unlock();
        bool keys_only=p->op==SC_UNLOCK_REPLAY && !p->width && !p->height;
        if (!keys_only && (p->width!=size.width || p->height!=size.height || size.width<2 || size.height<2)) {
            unlock_emit(c,(struct sc_unlock_packet){.op=SC_UNLOCK_ENDED,.token=p->token,.reason=SC_UNLOCK_GEOMETRY});
            goto end;
        }
        if (c->unlock.mode || c->user_touches || (p->op==SC_UNLOCK_REPLAY &&
                (unlock_press_queued(c) || p->elapsed_us!=c->user_input_epoch))) {
            unlock_emit(c,(struct sc_unlock_packet){.op=SC_UNLOCK_ENDED,.token=p->token,.reason=SC_UNLOCK_USER});
            goto end;
        }
        c->unlock=(struct sc_unlock_state){.token=p->token,.mode=p->op,.width=p->width,.height=p->height,.started=sc_tick_now()};
        if (!unlock_emit(c,(struct sc_unlock_packet){.op=p->op==SC_UNLOCK_RECORD?SC_UNLOCK_RECORDING:SC_UNLOCK_REPLAYING,
            .token=p->token,.width=p->width,.height=p->height})) unlock_finish(c,SC_UNLOCK_IO);
    } else if (p->token==c->unlock.token) {
        if (p->op==SC_UNLOCK_END || (p->op==SC_UNLOCK_STOP_RECORD && c->unlock.mode==SC_UNLOCK_RECORD)) {
            unlock_finish(c,p->op==SC_UNLOCK_END ? p->reason : SC_UNLOCK_OK);
        } else if (p->op==SC_UNLOCK_STEP && c->unlock.mode==SC_UNLOCK_REPLAY) {
            if ((c->unlock.width && !sc_unlock_same_size(&c->unlock,size.width,size.height)) || !sc_unlock_step(&c->unlock,p)) {
                unlock_finish(c,SC_UNLOCK_INVALID); goto end;
            }
            struct sc_control_msg msg={.type=SC_CONTROL_MSG_TYPE_UNLOCK_STEP,.unlock=*p};
            if (sc_control_msg_queue_push(&c->queue,&msg,false)!=SC_CONTROL_ACCEPTED) unlock_finish(c,SC_UNLOCK_LIMIT);
            else sc_cond_signal(&c->msg_cond);
            sc_unlock_wipe(&msg,sizeof(msg));
        }
    }
end:
    sc_mutex_unlock(&c->mutex);
#else
    (void)c;(void)p;(void)size;
#endif
}

static void
sc_controller_receiver_on_ended(struct sc_receiver *receiver, bool error,
                                void *userdata) {
    (void) receiver;

    struct sc_controller *controller = userdata;
    // Forward the event to the controller listener
    controller->cbs->on_ended(controller, error, controller->cbs_userdata);
}

bool
sc_controller_init(struct sc_controller *controller, sc_socket control_socket,
                   const struct sc_controller_callbacks *cbs,
                   void *cbs_userdata) {
    sc_vecdeque_init(&controller->queue);

    // Add 4 to support 4 non-droppable events without re-allocation
    bool ok = sc_vecdeque_reserve(&controller->queue,
                                  SC_CONTROL_MSG_QUEUE_LIMIT + 4);
    if (!ok) {
        return false;
    }

    static const struct sc_receiver_callbacks receiver_cbs = {
        .on_ended = sc_controller_receiver_on_ended,
    };

    ok = sc_receiver_init(&controller->receiver, control_socket, &receiver_cbs,
                          controller);
    if (!ok) {
        sc_vecdeque_destroy(&controller->queue);
        return false;
    }

    ok = sc_mutex_init(&controller->mutex);
    if (!ok) {
        sc_receiver_destroy(&controller->receiver);
        sc_vecdeque_destroy(&controller->queue);
        return false;
    }

    ok = sc_cond_init(&controller->msg_cond);
    if (!ok) {
        sc_receiver_destroy(&controller->receiver);
        sc_mutex_destroy(&controller->mutex);
        sc_vecdeque_destroy(&controller->queue);
        return false;
    }

    controller->control_socket = control_socket;
    controller->stopped = false;
    memset(&controller->unlock, 0, sizeof(controller->unlock));
    memset(&controller->unlock_presentation,0,sizeof(controller->unlock_presentation));
    memset(&controller->unlock_pending_end,0,sizeof(controller->unlock_pending_end));
    controller->unlock_output_ready = false;
    controller->unlock_output_failed = false;
    controller->user_touches = 0;
    controller->user_input_epoch = 0;
    controller->unlock_releases = 0;
    atomic_init(&controller->unlock_shortcut, false);

    controller->resize_display.width = 0;
    controller->resize_display.height = 0;

    assert(cbs && cbs->on_ended);
    controller->cbs = cbs;
    controller->cbs_userdata = cbs_userdata;

    return true;
}

void
sc_controller_configure(struct sc_controller *controller,
                        struct sc_acksync *acksync,
                        struct sc_uhid_devices *uhid_devices) {
    controller->receiver.acksync = acksync;
    controller->receiver.uhid_devices = uhid_devices;
}

void
sc_controller_destroy(struct sc_controller *controller) {
    sc_cond_destroy(&controller->msg_cond);
    sc_mutex_destroy(&controller->mutex);

    while (!sc_vecdeque_is_empty(&controller->queue)) {
        struct sc_control_msg *msg = sc_vecdeque_popref(&controller->queue);
        assert(msg);
        sc_control_msg_destroy(msg);
    }
    sc_vecdeque_destroy(&controller->queue);

    sc_receiver_destroy(&controller->receiver);
}

bool
sc_controller_push_msg(struct sc_controller *controller,
                       const struct sc_control_msg *msg) {
    // RESIZE_DISPLAY messages are handled separately
    assert(msg->type != SC_CONTROL_MSG_TYPE_RESIZE_DISPLAY);

    bool pushed = false;
    bool overloaded = false;

    sc_mutex_lock(&controller->mutex);
    if (controller->stopped) {
        sc_mutex_unlock(&controller->mutex);
        return false;
    }
#ifdef __APPLE__
    if (controller->unlock.mode == SC_UNLOCK_REPLAY) {
        if (unlock_user_press(msg)) unlock_finish(controller, SC_UNLOCK_USER);
        else if (unlock_hover(msg)) {
            sc_mutex_unlock(&controller->mutex);
            return true;
        }
    }
#endif
    bool was_empty = sc_vecdeque_is_empty(&controller->queue);
    enum sc_control_queue_result result;
    if (controller->unlock.mode == SC_UNLOCK_RECORD) {
        result = controller->queue.size < SC_CONTROL_MSG_HARD_LIMIT && sc_vecdeque_push(&controller->queue,*msg)
            ? SC_CONTROL_ACCEPTED : SC_CONTROL_OVERLOADED;
#ifdef __APPLE__
        if (result == SC_CONTROL_OVERLOADED) {
            unlock_finish(controller, SC_UNLOCK_LIMIT);
            result = sc_control_msg_queue_push(&controller->queue, msg, controller->resize_display.width != 0);
        }
#endif
    } else result = sc_control_msg_queue_push(&controller->queue, msg, controller->resize_display.width != 0);
    pushed = result == SC_CONTROL_ACCEPTED;
    overloaded = result == SC_CONTROL_OVERLOADED;
#ifdef __APPLE__
    if (pushed) unlock_record_event(controller,msg);
    else if (controller->unlock.mode) unlock_finish(controller,SC_UNLOCK_LIMIT);
#endif
    if (pushed && msg->type == SC_CONTROL_MSG_TYPE_INJECT_TOUCH_EVENT) {
        if (msg->inject_touch_event.action == AMOTION_EVENT_ACTION_DOWN) ++controller->user_touches;
        else if (msg->inject_touch_event.action == AMOTION_EVENT_ACTION_UP && controller->user_touches) --controller->user_touches;
        else if (msg->inject_touch_event.action == AMOTION_EVENT_ACTION_CANCEL) controller->user_touches=0;
    }
    if (overloaded) controller->stopped = true;
    if ((pushed && was_empty) || overloaded) sc_cond_signal(&controller->msg_cond);

    sc_mutex_unlock(&controller->mutex);

    if (overloaded) {
        LOGE("Control queue overloaded; closing the screen session");
        net_interrupt(controller->control_socket);
    }

    return pushed;
}

void
sc_controller_resize_display(struct sc_controller *controller,
                             uint16_t width, uint16_t height) {
    assert(width && height);
    sc_mutex_lock(&controller->mutex);
    bool was_set = controller->resize_display.width;
    controller->resize_display.width = width;
    controller->resize_display.height = height;
    if (!was_set) {
        sc_cond_signal(&controller->msg_cond);
    }
    sc_mutex_unlock(&controller->mutex);
}

static bool
process_msg(struct sc_controller *controller,
            const struct sc_control_msg *msg, bool *eos) {
    static uint8_t serialized_msg[SC_CONTROL_MSG_MAX_SIZE];
    size_t length = sc_control_msg_serialize(msg, serialized_msg);
    if (!length) {
        *eos = false;
        return false;
    }

    ssize_t w =
        net_send_all(controller->control_socket, serialized_msg, length);
    if (sc_control_msg_unlock_protected()) sc_unlock_wipe(serialized_msg, length);
    if ((size_t) w != length) {
        *eos = true;
        return false;
    }

    return true;
}

static void
send_unlock_releases(struct sc_controller *controller) {
    bool sent = true;
    while (sent) {
        sc_mutex_lock(&controller->mutex);
        if (sc_vecdeque_is_empty(&controller->queue)) {
            sc_mutex_unlock(&controller->mutex);
            return;
        }
        struct sc_control_msg *slot = sc_vecdeque_popref(&controller->queue);
        struct sc_control_msg msg = *slot;
        sc_unlock_wipe(slot, sizeof(*slot));
        sc_mutex_unlock(&controller->mutex);

        if (msg.type == SC_CONTROL_MSG_TYPE_UNLOCK_STEP
                && msg.unlock.op == SC_UNLOCK_END) {
            struct sc_unlock_packet release = msg.unlock;
            bool eos;
            sent = unlock_message(&release, &msg)
                && process_msg(controller, &msg, &eos);
            sc_unlock_wipe(&release, sizeof(release));
        }
        sc_control_msg_destroy(&msg);
    }
}

static int
run_controller(void *data) {
    struct sc_controller *controller = data;

    bool error = false;

    for (;;) {
        sc_mutex_lock(&controller->mutex);
        while (!controller->stopped
                && !controller->resize_display.width
                && sc_vecdeque_is_empty(&controller->queue)) {
            sc_cond_wait(&controller->msg_cond, &controller->mutex);
        }
        if (controller->stopped) {
            // stop immediately, do not process further msgs
            bool release = controller->unlock_releases;
            sc_mutex_unlock(&controller->mutex);
            if (release) send_unlock_releases(controller);
            LOGD("Controller stopped");
            break;
        }

        bool has_resize_display = controller->resize_display.width;
        assert(has_resize_display || !sc_vecdeque_is_empty(&controller->queue));

        struct sc_control_msg msg;

        if (has_resize_display) {
            msg.type = SC_CONTROL_MSG_TYPE_RESIZE_DISPLAY;
            msg.resize_display.width = controller->resize_display.width;
            msg.resize_display.height = controller->resize_display.height;
            controller->resize_display.width = 0;
            controller->resize_display.height = 0;
        } else {
            struct sc_control_msg *slot = sc_vecdeque_popref(&controller->queue);
            msg = *slot; sc_unlock_wipe(slot, sizeof(*slot));
        }
        struct sc_unlock_packet replay = {0};
        bool release = false;
        if (msg.type == SC_CONTROL_MSG_TYPE_UNLOCK_STEP) {
            replay = msg.unlock;
            release = replay.op == SC_UNLOCK_END;
            if (!release && (controller->unlock.mode != SC_UNLOCK_REPLAY || replay.token != controller->unlock.token)) {
                sc_control_msg_destroy(&msg); sc_unlock_wipe(&replay,sizeof(replay));
                sc_mutex_unlock(&controller->mutex); continue;
            }
            if (!unlock_message(&replay, &msg)) {
#ifdef __APPLE__
                unlock_finish(controller,SC_UNLOCK_IO);
#endif
                sc_unlock_wipe(&replay,sizeof(replay));
                sc_mutex_unlock(&controller->mutex); continue;
            }
        }
        sc_mutex_unlock(&controller->mutex);

        if (sc_get_log_level() <= SC_LOG_LEVEL_VERBOSE) {
            sc_control_msg_log(&msg);
        }

        bool eos;
        bool ok = process_msg(controller, &msg, &eos);
        if (ok && replay.action == SC_UNLOCK_KEY_TAP) {
            msg.inject_keycode.action = AKEY_EVENT_ACTION_UP;
            ok = process_msg(controller, &msg, &eos);
        }
        sc_control_msg_destroy(&msg);
        if (release) {
            sc_mutex_lock(&controller->mutex);
            --controller->unlock_releases;
            sc_cond_signal(&controller->msg_cond);
            sc_mutex_unlock(&controller->mutex);
        }
#ifdef __APPLE__
        if (replay.token) {
            sc_mutex_lock(&controller->mutex);
            if (controller->unlock.token == replay.token) {
                if (ok) {
                    controller->unlock.sent = replay.sequence;
                    if (replay.action == SC_UNLOCK_KEY_UP)
                        sc_unlock_key_set(controller->unlock.pressed, sc_unlock_key_index(replay.x), false);
                }
                if (!ok || !unlock_emit(controller,(struct sc_unlock_packet){.op=SC_UNLOCK_SENT,.token=replay.token,.sequence=replay.sequence}))
                    unlock_finish(controller,SC_UNLOCK_IO);
            }
            sc_mutex_unlock(&controller->mutex);
        }
#endif
        sc_unlock_wipe(&replay,sizeof(replay));
        if (!ok) {
            if (eos) {
                LOGD("Controller stopped (socket closed)");
            } // else error already logged
            error = !eos;
            break;
        }
    }

    sc_mutex_lock(&controller->mutex);
#ifdef __APPLE__
    unlock_finish(controller, SC_UNLOCK_IO);
#endif
    controller->unlock_releases = 0;
    sc_cond_signal(&controller->msg_cond);
    sc_mutex_unlock(&controller->mutex);

    controller->cbs->on_ended(controller, error, controller->cbs_userdata);

    return 0;
}

#ifdef __APPLE__
static int
run_relay_commands(void *data) {
    struct sc_relay_commands *reader = data;
    struct sc_controller *controller = reader->controller;
    struct sc_relay_command_parser parser = {0};
    char bytes[256];
    while (!atomic_load(&reader->stopped)) {
        if (controller) {
            sc_mutex_lock(&controller->mutex);
            unlock_flush_end(controller);
            sc_mutex_unlock(&controller->mutex);
        }
        struct pollfd fd = {.fd = STDIN_FILENO, .events = POLLIN};
        int ready = poll(&fd, 1, 100);
        if (ready < 0) {
            if (errno == EINTR) { continue; }
            break;
        }
        if (!ready) {
            if (!controller) continue;
            sc_mutex_lock(&controller->mutex);
            if (sc_unlock_expired(&controller->unlock,sc_tick_now())) unlock_finish(controller,SC_UNLOCK_TIMEOUT);
            sc_mutex_unlock(&controller->mutex); continue;
        }
        if (fd.revents & (POLLHUP | POLLERR | POLLNVAL)) {
            break;
        }
        if (!(fd.revents & POLLIN)) { continue; }
        ssize_t count = read(STDIN_FILENO, bytes, sizeof(bytes));
        if (count < 0 && errno == EINTR) { continue; }
        if (count <= 0) {
            break;
        }
        for (ssize_t i = 0; i < count; ++i) {
            enum sc_relay_command command = sc_relay_command_feed(&parser, bytes[i]);
            if (command == SC_RELAY_COMMAND_UNLOCK) {
                struct sc_unlock_packet *p=malloc(sizeof(*p));
                if (p) { *p=parser.unlock; if (!sc_push_event_with_data(SC_EVENT_RELAY_UNLOCK,p)) {sc_unlock_wipe(p,sizeof(*p));free(p);} }
                sc_unlock_wipe(&parser.unlock,sizeof(parser.unlock));
            } else if (command == SC_RELAY_COMMAND_KEYBOARD_ON || command == SC_RELAY_COMMAND_KEYBOARD_OFF) {
                sc_push_event_with_data(SC_EVENT_RELAY_KEYBOARD_SETTING, (void *)(uintptr_t)(command == SC_RELAY_COMMAND_KEYBOARD_ON));
            } else if (command == SC_RELAY_COMMAND_KEYBOARD_SWITCH) {
                sc_push_event(SC_EVENT_RELAY_KEYBOARD_SWITCH);
            } else if (command == SC_RELAY_COMMAND_SHOW_WINDOW) {
                sc_push_event(SC_EVENT_RELAY_SHOW_WINDOW);
            } else if (command == SC_RELAY_COMMAND_UI_STATE) {
                char *payload = strdup(parser.line + 9);
                if (payload && !sc_push_event_with_data(SC_EVENT_RELAY_UI, payload)) free(payload);
            } else if (command == SC_RELAY_COMMAND_SECURE_BUTTONS) {
                char *payload = strdup(parser.line + 15);
                sc_unlock_wipe(parser.line, strlen(parser.line));
                if (payload && !sc_push_event_with_data(SC_EVENT_RELAY_SECURE_BUTTONS, payload)) {
                    sc_unlock_wipe(payload, strlen(payload)); free(payload);
                }
            } else if (command == SC_RELAY_COMMAND_AWAIT_FRAME) {
                char *token = strdup(parser.guard_token);
                if (!token) goto end;
                if (!sc_push_event_with_data(SC_EVENT_RELAY_AWAIT_FRAME, token)) free(token);
            } else if (command >= SC_RELAY_COMMAND_GUARD_HOLD) {
                struct sc_relay_guard_request *request = malloc(sizeof(*request));
                if (!request) goto end;
                request->command = command;
                memcpy(request->token, parser.guard_token, sizeof(request->token));
                if (!sc_push_event_with_data(SC_EVENT_RELAY_GUARD, request)) free(request);
            } else if (controller && command != SC_RELAY_COMMAND_NONE) {
                const struct sc_control_msg msg = {
                    .type = command == SC_RELAY_COMMAND_ROTATE_DEVICE
                        ? SC_CONTROL_MSG_TYPE_ROTATE_DEVICE : SC_CONTROL_MSG_TYPE_RESET_VIDEO,
                };
                if (!sc_controller_push_msg(controller, &msg)) goto end;
            }
        }
        sc_unlock_wipe(bytes,sizeof(bytes));
    }
end:
    sc_unlock_wipe(bytes, sizeof(bytes));
    sc_unlock_wipe(&parser,sizeof(parser));
    if (!atomic_load(&reader->stopped)) sc_push_event(SC_EVENT_RELAY_PARENT_CLOSED);
    return 0;
}

bool
sc_relay_commands_start(struct sc_relay_commands *reader, struct sc_controller *controller) {
    const char *commands = getenv("ANDROID_RELAY_COMMANDS");
    if (!commands || strcmp(commands, "1")) return true;
    reader->controller = controller;
    atomic_init(&reader->stopped, false);
    return sc_thread_create(&reader->worker, run_relay_commands, "relay-command", reader);
}

void
sc_relay_commands_stop(struct sc_relay_commands *reader) {
    if (!reader->worker.thread) return;
    atomic_store(&reader->stopped, true);
    sc_thread_join(&reader->worker, NULL);
}
#endif

bool
sc_controller_start(struct sc_controller *controller) {
    LOGD("Starting controller thread");

    bool ok = sc_thread_create(&controller->thread, run_controller,
                               "scrcpy-ctl", controller);
    if (!ok) {
        LOGE("Could not start controller thread");
        return false;
    }

#ifdef __APPLE__
    controller->unlock_output_ready=unlock_output>=0;
#endif
    if (!sc_receiver_start(&controller->receiver)) {
        sc_controller_stop(controller);
        sc_thread_join(&controller->thread, NULL);
        return false;
    }

    return true;
}

void
sc_controller_stop(struct sc_controller *controller) {
    sc_mutex_lock(&controller->mutex);
#ifdef __APPLE__
    unlock_finish(controller,SC_UNLOCK_IO);
#endif
    controller->stopped = true;
    sc_cond_signal(&controller->msg_cond);
    sc_tick deadline = sc_tick_now() + SC_TICK_FROM_MS(200);
    while (controller->unlock_releases
            && sc_cond_timedwait(&controller->msg_cond, &controller->mutex, deadline)) {
    }
    sc_mutex_unlock(&controller->mutex);
}

void
sc_controller_join(struct sc_controller *controller) {
    sc_thread_join(&controller->thread, NULL);
    sc_receiver_join(&controller->receiver);
}
