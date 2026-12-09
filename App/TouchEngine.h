#import <Foundation/Foundation.h>
#include <stdbool.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

// What the on-screen controls send the guest, and the only engine calls they make. The controller's buttons are the
// engine's PINGUIN_PAD_ bits; its sticks point down and right.
typedef struct {
    uint32_t buttons;
    int16_t lx, ly, rx, ry;
    uint8_t lt, rt;
    int8_t hatX, hatY;
} MDTouchPad;

// The guest's controller as the controls hold it; NULL once they are gone.
void MDTouchSetPad(const MDTouchPad *_Nullable pad);
void MDTouchKey(uint32_t keysym, bool down);
// X's buttons: 1 left, 2 middle, 3 right; 4 and 5 turn the wheel a step at each press.
void MDTouchMouseButton(int button, bool down);
void MDTouchMouseMotion(int dx, int dy);

NS_ASSUME_NONNULL_END
