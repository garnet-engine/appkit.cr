#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include <pthread.h>
#include <cstdio>
#include <new>
#include <memory>
#include <deque>
#include <bitset>
#include <string>
#include <cstdint>
#include <cmath>
#include <atomic>

// Optional AppKit presentation adapter. Offscreen rendering does not link it.
//
// Built with -fno-exceptions -fno-objc-exceptions (see Makefile): the bridge
// raises nothing and catches nothing, so it links no C++ or Objective-C
// exception personality. A program that also links Crystal, Rust and C++
// code would otherwise carry more personalities than compact unwind can
// encode. An AppKit exception here terminates the process.
// Values match AppKit::Event::Kind.
enum { KeyDown = 1, KeyUp, KeyRepeat, MouseDown, MouseUp, MouseMove, Scroll, Text, FocusIn, FocusOut, MouseExit };
// Values match AppKit::PointerType.
enum { PointerMouse = 0, PointerPen, PointerTouch, PointerEraser };
struct gmt_event {
  int32_t kind, code, modifiers, button;
  double x, y, dx, dy;
  uint32_t codepoint;
  // Pointer events: device type, pressure 0..1, tilt in degrees (W3C
  // Pointer Events convention: +x right, +y toward the user) and whether a
  // pen is near the tablet.
  int32_t pointer_type;
  float pressure, tilt_x, tilt_y;
  int32_t in_range;
};
struct DropBatch {
  std::string paths;
  double x, y;
};
struct Window;
@interface GarnetWindowDelegate : NSObject <NSWindowDelegate>
@property(nonatomic) Window *owner;
@end
@interface GarnetContentView : NSView <NSDraggingDestination, NSTextInputClient>
@property(nonatomic) BOOL textActive;
@property(nonatomic) NSRect caret;
@property(nonatomic, copy) NSString *mark;
@property(nonatomic) NSRange markSelection;
- (void)cancelMark;
@property(nonatomic) Window *owner;
@end
struct Window {
  NSWindow *window;
  CAMetalLayer *layer;
  id<MTLCommandQueue> queue;
  id<MTLRenderPipelineState> pipeline;
  GarnetWindowDelegate *delegate;
  std::deque<gmt_event> events;
  std::deque<DropBatch> drops;
  std::deque<std::string> preedits;
  std::bitset<65536> composingKeys;
  bool close_requested = false;
  bool focused = false;
  bool inside = false;
  // The pen in proximity is its eraser end.
  bool eraser = false;
  NSEventModifierFlags flags = 0;
  // Pointer lock: requested by the game, applied while the window is key.
  bool want_lock = false;
  bool locked = false;
  bool cursor_hidden = false;
  int cursor_shape = 0;
  // Windowed placement to restore after borderless mode.
  int mode = 0;
  NSRect windowed_frame = NSZeroRect;
  NSWindowStyleMask windowed_style = 0;
  // Live-resize synchronization callback & state.
  void (*resize_cb)(void *) = nullptr;
  void *resize_ctx = nullptr;
  bool vsync_enabled = true;
  bool unified_titlebar = false;
  double titlebar_height = 52.0;
  double titlebar_buttons_right = 88.0;
  NSEvent *last_mouse_down = nil;
  std::atomic<bool> in_live_resize{false};
  bool in_resize_callback = false;
  id<CAMetalDrawable> live_drawable = nil;
  std::atomic<bool> live_drawable_ready{false};
};
@implementation GarnetWindowDelegate
- (BOOL)windowShouldClose:(NSWindow *)sender { (void)sender; if (self.owner) self.owner->close_requested = true; return NO; }
- (void)windowWillStartLiveResize:(NSNotification *)notification {
  (void)notification;
  Window *w = self.owner;
  if (!w) return;
  w->live_drawable = nil;
  w->live_drawable_ready.store(false, std::memory_order_release);
  w->in_live_resize.store(true, std::memory_order_release);
  // Atomic CoreAnimation presentation during live drag-resize:
  // begin_live_resize_frame acquires the drawable on the main thread, the
  // render thread encodes + commits + waits until scheduled, and
  // end_live_resize_frame calls [drawable present] on the main thread inside
  // AppKit's active CATransaction.
  w->layer.presentsWithTransaction = YES;
}
- (void)windowDidResize:(NSNotification *)notification {
  (void)notification;
  Window *w = self.owner;
  if (!w || w->in_resize_callback || !w->resize_cb) return;
  NSSize backing = [w->window.contentView convertRectToBacking:w->window.contentView.bounds].size;
  if (backing.width <= 0 || backing.height <= 0) return;
  w->in_resize_callback = true;
  w->resize_cb(w->resize_ctx);
  w->in_resize_callback = false;
}
- (void)windowDidEndLiveResize:(NSNotification *)notification {
  (void)notification;
  Window *w = self.owner;
  if (!w) return;
  w->in_live_resize.store(false, std::memory_order_release);
  w->live_drawable = nil;
  w->live_drawable_ready.store(false, std::memory_order_release);
  w->layer.presentsWithTransaction = NO;
  w->layer.displaySyncEnabled = w->vsync_enabled ? YES : NO;
}
@end
static NSCursor *cursor_for_shape(int shape) {
  switch (shape) {
  case 1: return [NSCursor pointingHandCursor];
  case 2: return [NSCursor IBeamCursor];
  case 3: return [NSCursor crosshairCursor];
  case 4: return [NSCursor resizeLeftRightCursor];
  case 5: return [NSCursor resizeUpDownCursor];
  case 6: return [NSCursor openHandCursor];
  case 7: return [NSCursor operationNotAllowedCursor];
  default: return [NSCursor arrowCursor];
  }
}
static void push_text(Window *w, NSString *text) {
  for (NSUInteger i = 0; i < text.length; i++) {
    unichar c = [text characterAtIndex:i];
    uint32_t codepoint = c;
    if (CFStringIsSurrogateHighCharacter(c)) {
      if (i+1 >= text.length || !CFStringIsSurrogateLowCharacter([text characterAtIndex:i+1])) continue;
      codepoint = CFStringGetLongCharacterForSurrogatePair(c, [text characterAtIndex:++i]);
    } else if (CFStringIsSurrogateLowCharacter(c)) continue;
    if (codepoint < 32 || codepoint == 127 || (codepoint >= 0xF700 && codepoint <= 0xF8FF)) continue;
    gmt_event item = {};
    item.kind = Text;
    item.codepoint = codepoint;
    w->events.push_back(item);
  }
}
@implementation GarnetContentView
// The engine owns the document and selection. AppKit sees a local UTF-16
// composition buffer at the caret, never the surrounding document.
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)hasMarkedText { return self.mark.length > 0; }
- (NSRange)markedRange {
  return self.hasMarkedText ? NSMakeRange(0, self.mark.length) : NSMakeRange(NSNotFound, 0);
}
- (NSRange)selectedRange { return self.markSelection; }
- (NSArray<NSAttributedStringKey> *)validAttributesForMarkedText { return @[]; }
- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)actual {
  if (range.location >= self.mark.length) return nil;
  range.length = MIN(range.length, self.mark.length - range.location);
  if (actual) *actual = range;
  return [[NSAttributedString alloc] initWithString:[self.mark substringWithRange:range]];
}
- (NSUInteger)characterIndexForPoint:(NSPoint)point {
  (void)point;
  return self.markSelection.location;
}
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual {
  if (actual) *actual = range;
  NSRect rect = self.caret;
  if (!self.isFlipped) rect.origin.y = NSHeight(self.bounds) - NSMaxY(rect);
  return [self.window convertRectToScreen:[self convertRect:rect toView:nil]];
}
- (void)updateMark:(NSString *)text selection:(NSRange)selection {
  if (!self.owner || (!text.length && !self.hasMarkedText)) return;
  self.mark = text;
  selection.location = MIN(selection.location, text.length);
  selection.length = MIN(selection.length, text.length - selection.location);
  self.markSelection = selection;
  self.owner->preedits.emplace_back(text.UTF8String);
  gmt_event item = {};
  item.kind = Text;
  self.owner->events.push_back(item);
}
- (void)cancelMark {
  [self updateMark:@"" selection:NSMakeRange(0, 0)];
}
- (void)setMarkedText:(id)value selectedRange:(NSRange)selected replacementRange:(NSRange)range {
  if (!self.textActive || !self.owner) return;
  NSString *text = [value isKindOfClass:NSAttributedString.class] ? [value string] : value;
  if (self.hasMarkedText && range.location <= self.mark.length && range.length <= self.mark.length - range.location) {
    text = [self.mark stringByReplacingCharactersInRange:range withString:text];
    if (selected.location != NSNotFound) selected.location += range.location;
  }
  [self updateMark:text selection:selected];
}
- (void)insertText:(id)value replacementRange:(NSRange)range {
  if (!self.textActive || !self.owner) return;
  NSString *text = [value isKindOfClass:NSAttributedString.class] ? [value string] : value;
  if (self.hasMarkedText && range.location <= self.mark.length && range.length <= self.mark.length - range.location)
    text = [self.mark stringByReplacingCharactersInRange:range withString:text];
  [self cancelMark];
  push_text(self.owner, text);
}
- (void)unmarkText {
  if (self.hasMarkedText) [self insertText:self.mark replacementRange:NSMakeRange(NSNotFound, 0)];
}
- (void)doCommandBySelector:(SEL)command {
  // Garnet dispatches editing commands from the physical key events.
  if (command == @selector(cancelOperation:)) [self cancelMark];
}

- (void)resetCursorRects {
  if (!self.owner || self.owner->cursor_hidden) return;
  [self addCursorRect:self.bounds cursor:cursor_for_shape(self.owner->cursor_shape)];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
  NSPasteboard *pb = [sender draggingPasteboard];
  return [pb canReadObjectForClasses:@[[NSURL class]] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}]
    ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
  if (!self.owner) return NO;
  NSPasteboard *pb = [sender draggingPasteboard];
  NSArray *urls = [pb readObjectsForClasses:@[[NSURL class]] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
  if (!urls || urls.count == 0) return NO;
  NSPoint p = [self convertPoint:[sender draggingLocation] fromView:nil];
  DropBatch batch = {};
  batch.x = p.x;
  batch.y = self.isFlipped ? p.y : self.bounds.size.height - p.y;
  for (NSURL *url in urls) {
    NSString *path = url.path;
    if (!path || path.length == 0) continue;
    if (!batch.paths.empty()) batch.paths.push_back('\n');
    batch.paths.append(path.UTF8String);
  }
  if (!batch.paths.empty()) self.owner->drops.push_back(std::move(batch));
  return YES;
}
@end
static int32_t modifier_bits(NSEventModifierFlags flags) {
  int32_t bits = 0;
  if (flags & NSEventModifierFlagShift) bits |= 1;
  if (flags & NSEventModifierFlagControl) bits |= 2;
  if (flags & NSEventModifierFlagOption) bits |= 4;
  if (flags & NSEventModifierFlagCommand) bits |= 8;
  if (flags & NSEventModifierFlagCapsLock) bits |= 16;
  return bits;
}
static void push(Window *w, int32_t kind, NSEvent *event, int32_t code = 0) {
  gmt_event item = {};
  item.kind = kind;
  item.code = code;
  item.modifiers = modifier_bits(event ? event.modifierFlags : w->flags);
  if (event && event.window == w->window) {
    NSView *view = w->window.contentView;
    NSPoint p = [view convertPoint:event.locationInWindow fromView:nil];
    item.x = p.x;
    item.y = view.isFlipped ? p.y : view.bounds.size.height - p.y;
  }
  w->events.push_back(item);
}
static bool is_mouse(NSEventType type) {
  switch (type) {
  case NSEventTypeLeftMouseDown: case NSEventTypeRightMouseDown: case NSEventTypeOtherMouseDown:
  case NSEventTypeLeftMouseUp: case NSEventTypeRightMouseUp: case NSEventTypeOtherMouseUp:
  case NSEventTypeMouseMoved: case NSEventTypeLeftMouseDragged: case NSEventTypeRightMouseDragged:
  case NSEventTypeOtherMouseDragged: return true;
  default: return false;
  }
}
// Fills the pointer fields of the newest event from *event*. Tablet
// samples arrive as mouse events with the tablet-point subtype, or as pure
// tablet-point events when only pressure or tilt changed.
static void pointer_fields(Window *w, NSEvent *event) {
  gmt_event &item = w->events.back();
  item.in_range = 1;
  bool tablet = event.type == NSEventTypeTabletPoint || (is_mouse(event.type) && event.subtype == NSEventSubtypeTabletPoint);
  item.pressure = event.pressure;
  if (!tablet) { item.pointer_type = PointerMouse; return; }
  item.pointer_type = w->eraser ? PointerEraser : PointerPen;
  NSPoint tilt = event.tilt;
  item.tilt_x = (float)(tilt.x * 90.0);
  item.tilt_y = (float)(-tilt.y * 90.0);
}
static void translate(Window *w, NSEvent *event) {
  switch (event.type) {
  case NSEventTypeKeyDown: {
    GarnetContentView *view = (GarnetContentView *)w->window.contentView;
    bool shortcut = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl);
    // A Return, Escape or arrow owned by the IME must not also submit,
    // dismiss or move the field. Pair releases with forwarded presses only.
    if (!event.ARepeat) w->composingKeys[event.keyCode] = view.textActive && view.hasMarkedText && !shortcut;
    if (!w->composingKeys[event.keyCode])
      push(w, event.ARepeat ? KeyRepeat : KeyDown, event, event.keyCode);
    if (!shortcut) {
      if (view.textActive) [view interpretKeyEvents:@[event]];
      else push_text(w, event.characters);
    }
    break;
  }
  case NSEventTypeKeyUp:
    if (!w->composingKeys[event.keyCode]) push(w, KeyUp, event, event.keyCode);
    w->composingKeys.reset(event.keyCode);
    break;
  case NSEventTypeFlagsChanged: {
    NSEventModifierFlags mask = 0;
    switch (event.keyCode) {
    case 56: case 60: mask = NSEventModifierFlagShift; break;
    case 59: case 62: mask = NSEventModifierFlagControl; break;
    case 58: case 61: mask = NSEventModifierFlagOption; break;
    case 55: case 54: mask = NSEventModifierFlagCommand; break;
    case 57: mask = NSEventModifierFlagCapsLock; break;
    }
    if (mask) push(w, (event.modifierFlags & mask) ? KeyDown : KeyUp, event, event.keyCode);
    w->flags = event.modifierFlags;
    break;
  }
  case NSEventTypeLeftMouseDown: case NSEventTypeRightMouseDown: case NSEventTypeOtherMouseDown:
    if (event.window == w->window) {
      if (event.type == NSEventTypeLeftMouseDown) w->last_mouse_down = event;
      push(w, MouseDown, event);
      w->events.back().button = (int32_t)event.buttonNumber;
      pointer_fields(w, event);
    }
    break;
  case NSEventTypeLeftMouseUp: case NSEventTypeRightMouseUp: case NSEventTypeOtherMouseUp:
    if (event.window == w->window) {
      if (event.type == NSEventTypeLeftMouseUp) w->last_mouse_down = nil;
      push(w, MouseUp, event);
      w->events.back().button = (int32_t)event.buttonNumber;
      pointer_fields(w, event);
    }
    break;
  case NSEventTypeMouseMoved: case NSEventTypeLeftMouseDragged: case NSEventTypeRightMouseDragged: case NSEventTypeOtherMouseDragged:
    if (event.window == w->window) {
      push(w, MouseMove, event);
      pointer_fields(w, event);
      gmt_event &item = w->events.back();
      item.dx = event.deltaX;
      item.dy = event.deltaY;
      NSSize size = w->window.contentView.bounds.size;
      bool inside = item.x >= 0 && item.y >= 0 && item.x < size.width && item.y < size.height;
      if (!inside && w->inside) push(w, MouseExit, nil);
      w->inside = inside;
    }
    break;
  case NSEventTypeTabletPoint:
    // Pressure or tilt changed without a move: a zero-delta move.
    if (event.window == w->window) { push(w, MouseMove, event); pointer_fields(w, event); }
    break;
  case NSEventTypeTabletProximity:
    w->eraser = event.isEnteringProximity && event.pointingDeviceType == NSPointingDeviceTypeEraser;
    if (!event.isEnteringProximity && w->inside) {
      // The pen left: report it out of range where the pointer is.
      gmt_event item = {};
      item.kind = MouseMove;
      item.modifiers = modifier_bits(w->flags);
      NSView *view = w->window.contentView;
      NSPoint p = [view convertPoint:w->window.mouseLocationOutsideOfEventStream fromView:nil];
      item.x = p.x;
      item.y = view.isFlipped ? p.y : view.bounds.size.height - p.y;
      item.pointer_type = event.pointingDeviceType == NSPointingDeviceTypeEraser ? PointerEraser : PointerPen;
      item.in_range = 0;
      w->events.push_back(item);
    }
    break;
  case NSEventTypeScrollWheel:
    if (event.window == w->window) {
      push(w, Scroll, event);
      double scale = event.hasPreciseScrollingDeltas ? 0.1 : 1.0;
      w->events.back().dx = event.scrollingDeltaX * scale;
      w->events.back().dy = event.scrollingDeltaY * scale;
    }
    break;
  default: break;
  }
}
static bool swallow(Window *w, NSEvent *event) {
  // Unhandled key events would make AppKit beep; the app receives them instead.
  if (event.type == NSEventTypeKeyDown || event.type == NSEventTypeKeyUp) return true;
  // In unified titlebar mode, keep traffic light buttons native in AppKit, but swallow
  // AppKit's titlebar drag/zoom handling over the custom toolbar area so UI controls
  // can be clicked/double-clicked freely and empty space explicitly triggers drag/zoom.
  if (w->unified_titlebar && event.type == NSEventTypeLeftMouseDown && event.window == w->window) {
    NSView *view = w->window.contentView;
    if (view) {
      NSPoint p = [view convertPoint:event.locationInWindow fromView:nil];
      double top_y = view.isFlipped ? p.y : (view.bounds.size.height - p.y);
      if (top_y >= 0.0 && top_y <= w->titlebar_height && p.x >= w->titlebar_buttons_right) {
        return true;
      }
    }
  }
  return false;
}
static thread_local char window_error[2048] = {};
static int fail_window(NSString *message) {
  snprintf(window_error,sizeof(window_error),"%s",message ? message.UTF8String : "Metal window operation failed");
  return 0;
}
static const char *present_shader = R"MSL(
#include <metal_stdlib>
using namespace metal;
struct Out { float4 position [[position]]; float2 uv; };
vertex Out present_vertex(uint i [[vertex_id]]) {
 const float2 p[] = {float2(-1,1),float2(-1,-1),float2(1,1),float2(1,-1)};
 const float2 uv[] = {float2(0,0),float2(0,1),float2(1,0),float2(1,1)};
 return {float4(p[i],0,1),uv[i]};
}
fragment float4 present_fragment(Out in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
 constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::nearest);
 return tex.sample(s,in.uv);
}
)MSL";
static void sync_lock(Window *w);
extern "C" {
const char *gmt_window_error() { return window_error; }
Window *gmt_window_open_ex(int width,int height,const char *title,int visible,int resizable) {
 @autoreleasepool {
  if (!pthread_main_np() || width<=0 || height<=0) { fail_window(@"Window creation requires main thread and positive dimensions"); return nullptr; }
  std::unique_ptr<Window> w(new(std::nothrow) Window());
  if (!w) { fail_window(@"Window allocation failed"); return nullptr; }
  [NSApplication sharedApplication];
  [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
  [NSApp finishLaunching];
  NSWindowStyleMask style = NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable;
  if (resizable) style |= NSWindowStyleMaskResizable;
  w->window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,width,height)
    styleMask:style backing:NSBackingStoreBuffered defer:NO];
  w->window.releasedWhenClosed=NO;
  w->window.acceptsMouseMovedEvents=YES;
  w->delegate=[GarnetWindowDelegate new];
  w->delegate.owner=w.get();
  w->window.delegate=w->delegate;
  w->window.title=[NSString stringWithUTF8String:title];
  GarnetContentView *contentView=[[GarnetContentView alloc] initWithFrame:NSMakeRect(0,0,width,height)];
  contentView.owner=w.get();
  [contentView registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
  w->window.contentView=contentView;
  [w->window makeFirstResponder:contentView];
  w->layer=[CAMetalLayer layer];
  w->layer.pixelFormat=MTLPixelFormatBGRA8Unorm_sRGB;
  w->layer.framebufferOnly=YES;
  w->layer.opaque=YES;
  w->layer.displaySyncEnabled=YES;
  w->layer.contentsGravity=kCAGravityTopLeft;
  w->layer.autoresizingMask=kCALayerWidthSizable|kCALayerHeightSizable;
  CGColorSpaceRef colorSpace=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  w->layer.colorspace=colorSpace;
  CGColorSpaceRelease(colorSpace);
  w->window.contentView.wantsLayer=YES;
  w->window.contentView.layer=w->layer;
  w->window.contentView.layerContentsRedrawPolicy=NSViewLayerContentsRedrawDuringViewResize;
  NSSize backing=[w->window.contentView convertRectToBacking:w->window.contentView.bounds].size;
  w->layer.contentsScale=w->window.backingScaleFactor;
  w->layer.drawableSize=backing;
  [w->window center];
  if (visible) {
    [w->window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
  }
  return w.release();
 }
}
Window *gmt_window_open(int width,int height,const char *title) {
  return gmt_window_open_ex(width, height, title, 1, 1);
}
void gmt_window_close(Window *w) {
 @autoreleasepool {
  w->want_lock=false; sync_lock(w);
  if (w->cursor_hidden) { [NSCursor unhide]; w->cursor_hidden=false; }
  if (w->mode==2) NSApp.presentationOptions=NSApplicationPresentationDefault;
  if ([w->window.contentView isKindOfClass:[GarnetContentView class]]) {
    ((GarnetContentView *)w->window.contentView).owner=nullptr;
  }
  w->delegate.owner=nullptr; w->window.delegate=nil; [w->window close]; delete w;
 }
}
void gmt_window_set_title(Window *w,const char *title) {
 @autoreleasepool { w->window.title=[NSString stringWithUTF8String:title]; }
}
void gmt_window_set_close_requested(Window *w,int value) {
  w->close_requested = value != 0;
}
void gmt_window_set_resize_callback(Window *w, void (*cb)(void *), void *ctx) {
  w->resize_cb = cb;
  w->resize_ctx = ctx;
}
void gmt_window_begin_live_resize_frame(Window *w) {
 @autoreleasepool {
  NSSize s = [w->window.contentView convertRectToBacking:w->window.contentView.bounds].size;
  CGSize backing = CGSizeMake(llround(s.width), llround(s.height));
  if (backing.width <= 0 || backing.height <= 0) return;
  CGFloat scale = w->window.backingScaleFactor;
  if (w->layer.contentsScale != scale) w->layer.contentsScale = scale;
  if (w->layer.drawableSize.width != backing.width || w->layer.drawableSize.height != backing.height) {
    w->layer.drawableSize = backing;
  }
  if (w->in_live_resize.load(std::memory_order_acquire)) {
    w->live_drawable_ready.store(false, std::memory_order_release);
    w->live_drawable = [w->layer nextDrawable];
  }
 }
}
void gmt_window_end_live_resize_frame(Window *w) {
 @autoreleasepool {
  id<CAMetalDrawable> drawable = w->live_drawable;
  bool ready = w->live_drawable_ready.load(std::memory_order_acquire);
  w->live_drawable = nil;
  w->live_drawable_ready.store(false, std::memory_order_release);
  if (drawable && ready) {
    [drawable present];
  }
 }
}
void gmt_window_post_empty_event() {
 @autoreleasepool {
  NSEvent *ev = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
    location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0];
  if (ev) [NSApp postEvent:ev atStart:NO];
 }
}
// 0=Arrow, 1=Hand, 2=Text, 3=Crosshair, 4=ResizeH, 5=ResizeV, 6=Move, 7=Forbidden, 8=Hidden
void gmt_window_set_cursor(Window *w,int shape) {
 @autoreleasepool {
  w->cursor_shape = shape;
  if (shape == 8) {
    if (!w->cursor_hidden) { [NSCursor hide]; w->cursor_hidden = true; }
    [w->window invalidateCursorRectsForView:w->window.contentView];
    return;
  }
  if (w->cursor_hidden) { [NSCursor unhide]; w->cursor_hidden = false; }
  NSCursor *c = cursor_for_shape(shape);
  [w->window invalidateCursorRectsForView:w->window.contentView];
  [c set];
 }
}
int32_t gmt_window_modifiers(Window *w) {
  (void)w;
  return modifier_bits([NSEvent modifierFlags]);
}
void *gmt_window_metal_layer(Window *w) { return (__bridge void *)w->layer; }
void *gmt_window_ns_window(Window *w) { return (__bridge void *)w->window; }
void *gmt_window_ns_view(Window *w) { return (__bridge void *)w->window.contentView; }
void gmt_window_sync_layer(Window *w,int width,int height,double scale) {
 @autoreleasepool {
  if (scale > 0.0) w->layer.contentsScale = scale;
  if (width > 0 && height > 0) w->layer.drawableSize = CGSizeMake(width, height);
 }
}
char *gmt_window_next_drop(Window *w,double *x,double *y) {
  if (w->drops.empty()) return nullptr;
  DropBatch b = std::move(w->drops.front());
  w->drops.pop_front();
  if (x) *x = b.x;
  if (y) *y = b.y;
  return strdup(b.paths.c_str());
}
// Content size in points.
void gmt_window_set_size(Window *w,int width,int height) {
 @autoreleasepool { if (width>0 && height>0 && w->mode==0) [w->window setContentSize:NSMakeSize(width,height)]; }
}
// Smallest content size in points; zero removes the limit.
void gmt_window_set_min_size(Window *w,int width,int height) {
 @autoreleasepool { w->window.contentMinSize = (width>0 && height>0) ? NSMakeSize(width,height) : NSMakeSize(1,1); }
}
// 0 windowed, 1 native full screen (its own Space), 2 borderless over the
// window's screen with the menu bar and Dock hidden.
void gmt_window_set_mode(Window *w,int mode) {
 @autoreleasepool {
  if (mode==w->mode || mode<0 || mode>2) return;
  bool native=(w->window.styleMask & NSWindowStyleMaskFullScreen)!=0;
  if (w->mode==2) {
    NSApp.presentationOptions=NSApplicationPresentationDefault;
    w->window.styleMask=w->windowed_style;
    w->window.level=NSNormalWindowLevel;
    [w->window setFrame:w->windowed_frame display:YES];
  }
  if (mode==1) {
    w->window.collectionBehavior |= NSWindowCollectionBehaviorFullScreenPrimary;
    if (!native) [w->window toggleFullScreen:nil];
  } else {
    if (native) [w->window toggleFullScreen:nil];
    if (mode==2) {
      w->windowed_frame=w->window.frame;
      w->windowed_style=w->window.styleMask;
      NSScreen *screen=w->window.screen ?: NSScreen.mainScreen;
      w->window.styleMask=NSWindowStyleMaskBorderless;
      w->window.level=NSMainMenuWindowLevel+1;
      [w->window setFrame:screen.frame display:YES];
      NSApp.presentationOptions=NSApplicationPresentationHideDock|NSApplicationPresentationHideMenuBar;
      [w->window makeKeyAndOrderFront:nil];
    }
  }
  w->mode=mode;
 }
}
void gmt_window_set_vsync(Window *w,int enabled) {
  w->vsync_enabled = enabled != 0;
  if (!w->in_live_resize.load(std::memory_order_acquire)) {
    w->layer.displaySyncEnabled = w->vsync_enabled ? YES : NO;
  }
}
void gmt_window_set_pointer_lock(Window *w,int locked) {
 @autoreleasepool { w->want_lock = locked != 0; sync_lock(w); }
}
// Locks the pointer while requested and the window is key, so switching
// away from a game never leaves the system cursor hidden and frozen.
static void sync_lock(Window *w) {
  bool lock = w->want_lock && w->focused;
  if (lock == w->locked) return;
  w->locked = lock;
  if (lock) {
    NSRect frame = [w->window convertRectToScreen:w->window.contentView.frame];
    CGFloat top = NSScreen.screens.firstObject.frame.size.height;
    CGWarpMouseCursorPosition(CGPointMake(NSMidX(frame), top - NSMidY(frame)));
    CGAssociateMouseAndMouseCursorPosition(false);
    [NSCursor hide];
  } else {
    CGAssociateMouseAndMouseCursorPosition(true);
    [NSCursor unhide];
  }
}
static void sync_focus(Window *w) {
  bool focused = w->window.isKeyWindow;
  if (focused != w->focused) {
    w->focused = focused;
    if (!focused) {
      GarnetContentView *view = (GarnetContentView *)w->window.contentView;
      [view cancelMark];
      if (view.textActive) [view.inputContext discardMarkedText];
      w->composingKeys.reset();
    }
    gmt_event item = {};
    item.kind = focused ? FocusIn : FocusOut;
    w->events.push_back(item);
    sync_lock(w);
  }
}
int gmt_window_poll(Window *w) {
 @autoreleasepool {
  NSEvent *event;
  while ((event=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate distantPast]
    inMode:NSDefaultRunLoopMode dequeue:YES])) {
    translate(w, event);
    if (!swallow(w, event)) [NSApp sendEvent:event];
  }
  [NSApp updateWindows];
  sync_focus(w);
  return w->close_requested ? 0 : 1;
 }
}
// Blocks up to *seconds* for the next event without consuming it.
void gmt_window_wait(Window *w,double seconds) {
 (void)w;
 @autoreleasepool {
  [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]
    inMode:NSDefaultRunLoopMode dequeue:NO];
 }
}
// Translates *event* (an NSEvent) as if AppKit had delivered it to *w*, for
// synthetic events such as tablet samples built from a CGEvent, which carry
// no window.
void gmt_window_feed(Window *w,void *event) {
 @autoreleasepool {
  NSEvent *e = (__bridge NSEvent *)event;
  if (e.type == NSEventTypeTabletProximity || e.window == w->window) { translate(w, e); return; }
  // Rebuild window-less mouse events on this window so translate accepts
  // them; tablet subtype, pressure and tilt are read from the original.
  if (!is_mouse(e.type) && e.type != NSEventTypeTabletPoint) return;
  NSEventType type = e.type == NSEventTypeTabletPoint ? NSEventTypeMouseMoved : e.type;
  NSEvent *placed = [NSEvent mouseEventWithType:type location:e.locationInWindow modifierFlags:e.modifierFlags
    timestamp:e.timestamp windowNumber:w->window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:e.pressure];
  if (!placed) return;
  size_t first = w->events.size();
  translate(w, placed);
  if (w->events.size() <= first) return;
  // Re-read the pointer from the original event into the translated one;
  // translate may have appended a MouseExit after it.
  std::deque<gmt_event> tail(w->events.begin() + first + 1, w->events.end());
  w->events.resize(first + 1);
  pointer_fields(w, e);
  w->events.insert(w->events.end(), tail.begin(), tail.end());
 }
}
void gmt_window_text_rect(Window *w, int active, int x, int y, int width, int height) {
 @autoreleasepool {
  GarnetContentView *view = (GarnetContentView *)w->window.contentView;
  view.textActive = active != 0;
  view.caret = NSMakeRect(x, y, width, height);
  if (active) {
    [view.inputContext invalidateCharacterCoordinates];
  } else {
    [view cancelMark];
    [view.inputContext discardMarkedText];
  }
 }
}
// Text events with no scalar carry one preedit snapshot in FIFO order.
char *gmt_window_take_preedit(Window *w) {
  if (w->preedits.empty()) return nullptr;
  char *text = strdup(w->preedits.front().c_str());
  w->preedits.pop_front();
  return text;
}
int gmt_window_next_event(Window *w,gmt_event *out) {
  if (w->events.empty()) return 0;
  *out = w->events.front();
  w->events.pop_front();
  return 1;
}
void gmt_window_logical_size(Window *w,double *width,double *height) {
 @autoreleasepool {
  NSSize s=w->window.contentView.bounds.size;
  *width=s.width; *height=s.height;
 }
}
double gmt_window_scale(Window *w) { return w->window.backingScaleFactor; }
int gmt_window_focused(Window *w) { return w->window.isKeyWindow ? 1 : 0; }
int gmt_window_miniaturized(Window *w) { return w->window.miniaturized ? 1 : 0; }
void gmt_window_set_visible(Window *w,int visible) {
 @autoreleasepool {
  if (visible) {
    [w->window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
  } else {
    [w->window orderOut:nil];
  }
 }
}
void gmt_window_configure_unified_titlebar(Window *w, double titlebar_height) {
 @autoreleasepool {
  NSWindow *win = w->window;
  win.styleMask |= NSWindowStyleMaskFullSizeContentView;
  win.titlebarAppearsTransparent = YES;
  win.titleVisibility = NSWindowTitleHidden;
  if (@available(macOS 11.0, *)) {
    win.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    // Attach an empty native NSToolbar so macOS itself centers the traffic-light
    // window controls with symmetric top/bottom/left inset concentric with the
    // window corner radius (Unified = 52pt with 19pt inset; UnifiedCompact = 40pt).
    if (!win.toolbar) {
      NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:@"GarnetUnifiedToolbar"];
      win.toolbar = toolbar;
    }
    win.toolbarStyle = (titlebar_height >= 48.0)
      ? NSWindowToolbarStyleUnified
      : NSWindowToolbarStyleUnifiedCompact;
  }

  [win layoutIfNeeded];
  NSView *cv = win.contentView;
  if (cv) {
    cv.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    if (cv.superview) {
      cv.frame = cv.superview.bounds;
    }
    if (cv.layer) {
      cv.layer.frame = cv.bounds;
    }
    [cv setNeedsLayout:YES];
    [cv layoutSubtreeIfNeeded];
    NSSize backing = [cv convertRectToBacking:cv.bounds].size;
    if (backing.width > 0 && backing.height > 0) {
      w->layer.contentsScale = win.backingScaleFactor;
      w->layer.drawableSize = CGSizeMake(llround(backing.width), llround(backing.height));
    }
  }

  NSButton *closeBtn = [win standardWindowButton:NSWindowCloseButton];
  if (closeBtn && closeBtn.superview) {
    NSView *titlebarView = closeBtn.superview;
    for (NSView *sub in titlebarView.subviews) {
      if ([sub isKindOfClass:[NSVisualEffectView class]]) {
        sub.hidden = YES;
      }
    }
  }
  NSButton *zoomBtn = [win standardWindowButton:NSWindowZoomButton];
  if (zoomBtn) {
    w->titlebar_buttons_right = NSMaxX(zoomBtn.frame) + 8.0;
  }
  w->unified_titlebar = true;
  w->titlebar_height = titlebar_height > 0.0 ? titlebar_height : 52.0;
 }
}
void gmt_window_set_appearance(Window *w, int dark) {
 @autoreleasepool {
  NSAppearanceName name = dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua;
  w->window.appearance = [NSAppearance appearanceNamed:name];
 }
}
void gmt_window_zoom(Window *w) {
 @autoreleasepool {
  [w->window performZoom:nil];
 }
}
void gmt_window_minimize(Window *w) {
 @autoreleasepool {
  [w->window miniaturize:nil];
 }
}
void gmt_window_begin_drag(Window *w) {
 @autoreleasepool {
  NSEvent *ev = w->last_mouse_down ?: [NSApp currentEvent];
  if (ev && ev.window == w->window) {
    w->last_mouse_down = nil;
    [w->window performWindowDragWithEvent:ev];
    // AppKit's modal drag loop consumes the terminating mouseUp; synthesize a
    // release so Garnet's input router never gets stuck with Left held.
    gmt_event up = {};
    up.kind = MouseUp;
    up.button = 0;
    up.modifiers = modifier_bits([NSEvent modifierFlags]);
    NSView *view = w->window.contentView;
    if (view) {
      NSPoint p = [view convertPoint:w->window.mouseLocationOutsideOfEventStream fromView:nil];
      up.x = p.x;
      up.y = view.isFlipped ? p.y : (view.bounds.size.height - p.y);
    }
    up.in_range = 1;
    w->events.push_back(up);
  }
 }
}
// Returns a malloc'd UTF-8 copy of the pasteboard text, or null.
char *gmt_clipboard_text() {
 @autoreleasepool {
  NSString *text=[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
  return text ? strdup(text.UTF8String) : nullptr;
 }
}
void gmt_clipboard_set_text(const char *text) {
 @autoreleasepool {
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:[NSString stringWithUTF8String:text] forType:NSPasteboardTypeString];
 }
}
void gmt_free(void *pointer) { free(pointer); }
void gmt_window_size(Window *w,int *width,int *height) {
 @autoreleasepool {
  NSSize s=[w->window.contentView convertRectToBacking:w->window.contentView.bounds].size;
  int iw = (int)llround(s.width);
  int ih = (int)llround(s.height);
  *width=iw; *height=ih;
  if (!w->in_live_resize.load(std::memory_order_acquire)) {
    CGFloat scale=w->window.backingScaleFactor;
    if (w->layer.contentsScale != scale) w->layer.contentsScale=scale;
    if (w->layer.drawableSize.width != iw || w->layer.drawableSize.height != ih) {
      w->layer.drawableSize=CGSizeMake(iw, ih);
    }
  }
 }
}
int gmt_window_present_on_queue(Window *w,void *texture,void *queue_ptr) {
 @autoreleasepool {
  id<MTLTexture> t=(__bridge id<MTLTexture>)texture;
  if (!w->pipeline) {
    w->layer.device=t.device;
    NSError *error=nil;
    id<MTLLibrary> library=[t.device newLibraryWithSource:[NSString stringWithUTF8String:present_shader] options:nil error:&error];
    if (!library) return fail_window(error.localizedDescription);
    MTLRenderPipelineDescriptor *p=[MTLRenderPipelineDescriptor new];
    p.vertexFunction=[library newFunctionWithName:@"present_vertex"];
    p.fragmentFunction=[library newFunctionWithName:@"present_fragment"];
    p.colorAttachments[0].pixelFormat=w->layer.pixelFormat;
    w->pipeline=[t.device newRenderPipelineStateWithDescriptor:p error:&error];
    if (!w->pipeline) return fail_window(error.localizedDescription);
  }
  if (t.device != w->layer.device) return fail_window(@"Window texture belongs to another Metal device");
  id<MTLCommandQueue> queue = nil;
  if (queue_ptr) {
    queue = (__bridge id<MTLCommandQueue>)queue_ptr;
  } else {
    if (!w->queue) w->queue = [t.device newCommandQueue];
    queue = w->queue;
  }
  if (!queue) return fail_window(@"Window command queue allocation failed");
  bool live = w->in_live_resize.load(std::memory_order_acquire);
  id<CAMetalDrawable> drawable = nil;
  if (live) {
    drawable = w->live_drawable;
    // Drop any stale pre-resize frame that was already in flight when live resize began.
    if (!drawable) return 1;
  } else {
    drawable = [w->layer nextDrawable];
    if (!drawable) return 1; // occluded or temporarily unavailable surface
  }
  MTLRenderPassDescriptor *pass=[MTLRenderPassDescriptor renderPassDescriptor];
  pass.colorAttachments[0].texture=drawable.texture;
  pass.colorAttachments[0].loadAction=MTLLoadActionDontCare;
  pass.colorAttachments[0].storeAction=MTLStoreActionStore;
  id<MTLCommandBuffer> command=[queue commandBuffer];
  id<MTLRenderCommandEncoder> encoder=[command renderCommandEncoderWithDescriptor:pass];
  if (!encoder) return fail_window(@"Window encoder allocation failed");
  [encoder setRenderPipelineState:w->pipeline];
  [encoder setFragmentTexture:t atIndex:0];
  [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
  [encoder endEncoding];
  if (live) {
    // Schedule the blit on the renderer's own queue (strict FIFO order after
    // the 2D render pass) and wait until completed so transient frame targets
    // cannot be overwritten before the blit reads them, then let the main
    // thread call [drawable present] atomically inside AppKit's CATransaction.
    [command commit];
    [command waitUntilCompleted];
    w->live_drawable_ready.store(true, std::memory_order_release);
  } else {
    [command presentDrawable:drawable];
    [command commit];
    [command waitUntilCompleted];
  }
  if (command.status==MTLCommandBufferStatusError) return fail_window(command.error.localizedDescription);
  return 1;
 }
}
int gmt_window_present(Window *w,void *texture) {
  return gmt_window_present_on_queue(w, texture, nullptr);
}
}
