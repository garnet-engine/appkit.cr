require "spec"
require "../src/appkit"

# Builds real tablet NSEvents from CGEvents, as a Wacom driver would post them.
@[Link(framework: "CoreGraphics")]
@[Link(framework: "CoreFoundation")]
@[Link(framework: "AppKit")]
@[Link("objc")]
lib LibTablet
  fun create_mouse = CGEventCreateMouseEvent(source : Void*, type : UInt32, x : Float64, y : Float64, button : UInt32) : Void*
  fun create = CGEventCreate(source : Void*) : Void*
  fun set_type = CGEventSetType(event : Void*, type : UInt32)
  fun set_int = CGEventSetIntegerValueField(event : Void*, field : UInt32, value : Int64)
  fun set_double = CGEventSetDoubleValueField(event : Void*, field : UInt32, value : Float64)
  fun release = CFRelease(object : Void*)
  fun get_class = objc_getClass(name : UInt8*) : Void*
  fun selector = sel_registerName(name : UInt8*) : Void*
  fun send = objc_msgSend(receiver : Void*, selector : Void*, argument : Void*) : Void*
end

private LEFT_DRAGGED   =  6_u32
private MOUSE_MOVED    =  5_u32
private TABLET_POINTER = 23_u32
private PROXIMITY      = 24_u32

private def ns_event(cg : Void*) : Void*
  LibTablet.send(LibTablet.get_class("NSEvent"), LibTablet.selector("eventWithCGEvent:"), cg)
ensure
  LibTablet.release(cg)
end

private def tablet(type : UInt32, x : Float64, y : Float64, pressure : Float64, tilt_x : Float64, tilt_y : Float64) : Void*
  # Pure tablet-point events start as mouse events, then change type.
  cg = LibTablet.create_mouse(nil, type == TABLET_POINTER ? MOUSE_MOVED : type, x, y, 0_u32)
  LibTablet.set_type(cg, type)
  LibTablet.set_int(cg, 7, 1)            # kCGMouseEventSubtype = tablet point
  LibTablet.set_double(cg, 2, pressure)  # kCGMouseEventPressure
  LibTablet.set_double(cg, 19, pressure) # kCGTabletEventPointPressure
  LibTablet.set_double(cg, 20, tilt_x)
  LibTablet.set_double(cg, 21, tilt_y)
  ns_event(cg)
end

private def proximity(entering : Bool, eraser : Bool) : Void*
  cg = LibTablet.create(nil)
  LibTablet.set_type(cg, PROXIMITY)
  LibTablet.set_int(cg, 37, eraser ? 3 : 1) # pointer type: pen 1, eraser 3
  LibTablet.set_int(cg, 38, entering ? 1 : 0)
  ns_event(cg)
end

private def events(window : AppKit::MetalWindow) : Array(AppKit::Event)
  list = [] of AppKit::Event
  window.each_event { |event| list << event }
  list
end

describe AppKit::Event do
  it "reports tablet pressure, tilt and the eraser end on pointer events" do
    AppKit::MetalWindow.open(200, 200, "pen") do |window|
      window.visible = false
      window.feed(proximity(true, false))
      window.feed(tablet(LEFT_DRAGGED, 40.0, 60.0, 0.4, 0.5, -0.25))
      move = events(window).find!(&.kind.mouse_move?)
      move.pointer_type.should eq(AppKit::PointerType::Pen)
      move.pressure.should be_close(0.4, 1e-3)
      move.tilt_x.should be_close(45, 0.1)
      move.tilt_y.should be_close(22.5, 0.1)
      move.in_range.should be_true
      move.x.should eq(40)

      # Pressure-only change: a pure tablet-point event becomes a zero-delta move.
      window.feed(tablet(TABLET_POINTER, 40.0, 60.0, 0.9, 0.0, 0.0))
      still = events(window).find!(&.kind.mouse_move?)
      {still.dx, still.dy}.should eq({0.0, 0.0})
      still.pressure.should be_close(0.9, 1e-3)

      window.feed(proximity(true, true))
      window.feed(tablet(LEFT_DRAGGED, 41.0, 60.0, 0.2, 0.0, 0.0))
      events(window).find!(&.kind.mouse_move?).pointer_type.should eq(AppKit::PointerType::Eraser)
    end
  end

  it "keeps plain mouse events typed as a mouse" do
    AppKit::MetalWindow.open(200, 200, "mouse") do |window|
      window.visible = false
      cg = LibTablet.create_mouse(nil, MOUSE_MOVED, 10.0, 10.0, 0_u32)
      window.feed(ns_event(cg))
      move = events(window).find!(&.kind.mouse_move?)
      move.pointer_type.should eq(AppKit::PointerType::Mouse)
      {move.tilt_x, move.tilt_y}.should eq({0_f32, 0_f32})
    end
  end
end
