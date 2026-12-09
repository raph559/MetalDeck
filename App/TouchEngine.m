#import "TouchEngine.h"
#include "pinguin.h"

// Through the public calls a front end with its own layouts uses (include/pinguin.h). A connected controller writes the
// guest's controller whole at each of its changes, so beside one the latest change wins until the engine merges both.
void MDTouchSetPad(const MDTouchPad *pad) {
    pinguin_native_gamepad state = {0};
    if (pad) {
        state.buttons = pad->buttons;
        state.lx = pad->lx;
        state.ly = pad->ly;
        state.rx = pad->rx;
        state.ry = pad->ry;
        state.lt = pad->lt;
        state.rt = pad->rt;
        state.hat_x = pad->hatX;
        state.hat_y = pad->hatY;
    }
    pinguin_native_set_gamepad(&state);
}

void MDTouchKey(uint32_t keysym, bool down) {
    pinguin_native_x11_key(keysym, down);
}

void MDTouchMouseButton(int button, bool down) {
    if (button == 4 || button == 5) {
        if (!down) return;
        pinguin_native_x11_button(button, 1);
        pinguin_native_x11_button(button, 0);
        return;
    }
    pinguin_native_x11_button(button, down);
}

void MDTouchMouseMotion(int dx, int dy) {
    if (dx || dy) pinguin_native_x11_motion(dx, dy);
}
