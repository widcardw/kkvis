#ifndef TrackpadTouchSupport_h
#define TrackpadTouchSupport_h

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 一个原始接触点的精简快照。只暴露显示判断需要的字段，
/// MultitouchSupport 的完整 Finger 结构不进入 Swift。
typedef struct {
    int32_t identifier;
    int32_t state;
    float x;     // normalized 0...1
    float y;     // normalized 0...1
    float size;  // 接触尺寸，手指约 0.1...0.9
} KKTouchContact;

/// 每个设备每帧回调一次。回调在 MultitouchSupport 的后台线程上执行，
/// 不得直接触碰 AppKit / SwiftUI。
typedef void (*KKTouchFrameHandler)(void *context,
                                    int deviceIndex,
                                    const KKTouchContact *contacts,
                                    int count,
                                    double timestamp);

/// 框架是否可加载、所需符号是否齐全。结果会缓存。
int KKTouchMonitorIsAvailable(void);

/// 创建监视器；不可用时返回 NULL。监视器应在 App 生命周期内复用，
/// 通过 Start / Stop 控制，不要频繁销毁（回调可能在途）。
void *KKTouchMonitorCreate(KKTouchFrameHandler handler, void *context);

/// 重新枚举并启动所有触摸设备，返回实际启动的设备数。
int KKTouchMonitorStart(void *monitor);

/// 停止回调。停止后不会再调用 handler。
void KKTouchMonitorStop(void *monitor);

#ifdef __cplusplus
}
#endif

#endif /* TrackpadTouchSupport_h */
