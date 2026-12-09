#import "TouchEngine.h"
#import "Gamepad.h"

// The engine merges the on-screen controller with a connected one, maps both to the keyboard and mouse for a game that
// reads no controller, and gives their Home to the app's guide handler.
void MDTouchSetPad(const MDTouchPad *pad) {
    if (!pad) {
        pinguin_gamepad_set_onscreen(NULL);
        return;
    }
    pinguin_native_gamepad state = {
        .buttons = pad->buttons, .lx = pad->lx, .ly = pad->ly, .rx = pad->rx, .ry = pad->ry,
        .lt = pad->lt, .rt = pad->rt, .hat_x = pad->hatX, .hat_y = pad->hatY,
    };
    pinguin_gamepad_set_onscreen(&state);
}

void MDTouchKey(uint32_t keysym, bool down) {
    pinguin_gamepad_onscreen_key(keysym, down);
}

void MDTouchMouseButton(int button, bool down) {
    pinguin_gamepad_onscreen_button(button, down);
}

void MDTouchMouseMotion(int dx, int dy) {
    if (dx || dy) pinguin_native_x11_motion(dx, dy);
}
