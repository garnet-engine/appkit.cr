require "metal"

@[Link(ldflags: "#{__DIR__}/../native/libappkit_bridge.a")]
@[Link("c++")]
@[Link(framework: "AppKit")]
@[Link(framework: "QuartzCore")]
@[Link(framework: "Metal")]
@[Link(framework: "CoreGraphics")]
lib LibAppKit
  fun main? = pthread_main_np : Int32
  fun error = gmt_window_error : UInt8*
  fun open = gmt_window_open(width : Int32, height : Int32, title : UInt8*) : Void*
  fun open_ex = gmt_window_open_ex(width : Int32, height : Int32, title : UInt8*, visible : Int32, resizable : Int32) : Void*
  fun close = gmt_window_close(window : Void*)
  fun set_title = gmt_window_set_title(window : Void*, title : UInt8*)
  fun set_close_requested = gmt_window_set_close_requested(window : Void*, value : Int32)
  fun post_empty_event = gmt_window_post_empty_event
  fun set_cursor = gmt_window_set_cursor(window : Void*, shape : Int32)
  fun modifiers = gmt_window_modifiers(window : Void*) : Int32
  fun metal_layer = gmt_window_metal_layer(window : Void*) : Void*
  fun ns_window = gmt_window_ns_window(window : Void*) : Void*
  fun ns_view = gmt_window_ns_view(window : Void*) : Void*
  fun sync_layer = gmt_window_sync_layer(window : Void*, width : Int32, height : Int32, scale : Float64)
  fun next_drop = gmt_window_next_drop(window : Void*, x : Float64*, y : Float64*) : UInt8*
  fun poll = gmt_window_poll(window : Void*) : Int32
  fun size = gmt_window_size(window : Void*, width : Int32*, height : Int32*)
  fun present = gmt_window_present(window : Void*, texture : Void*) : Int32
  fun wait = gmt_window_wait(window : Void*, seconds : Float64)
  fun next_event = gmt_window_next_event(window : Void*, event : Event*) : Int32
  fun logical_size = gmt_window_logical_size(window : Void*, width : Float64*, height : Float64*)
  fun scale = gmt_window_scale(window : Void*) : Float64
  fun focused = gmt_window_focused(window : Void*) : Int32
  fun miniaturized = gmt_window_miniaturized(window : Void*) : Int32
  fun set_visible = gmt_window_set_visible(window : Void*, visible : Int32)
  fun set_size = gmt_window_set_size(window : Void*, width : Int32, height : Int32)
  fun set_min_size = gmt_window_set_min_size(window : Void*, width : Int32, height : Int32)
  fun set_mode = gmt_window_set_mode(window : Void*, mode : Int32)
  fun set_vsync = gmt_window_set_vsync(window : Void*, enabled : Int32)
  fun set_pointer_lock = gmt_window_set_pointer_lock(window : Void*, locked : Int32)
  fun clipboard_text = gmt_clipboard_text : UInt8*
  fun clipboard_set_text = gmt_clipboard_set_text(text : UInt8*)
  fun free = gmt_free(pointer : Void*)
  fun feed = gmt_window_feed(window : Void*, event : Void*)

  struct Event
    kind : Int32
    code : Int32
    modifiers : Int32
    button : Int32
    x : Float64
    y : Float64
    dx : Float64
    dy : Float64
    codepoint : UInt32
    pointer_type : Int32
    pressure : Float32
    tilt_x : Float32
    tilt_y : Float32
    in_range : Int32
  end
end

module AppKit
  # Modifier keys held during an `Event`.
  @[Flags]
  enum Modifiers
    Shift
    Control
    Option
    Command
    CapsLock
  end

  # The device behind a pointer event. Values match the native bridge.
  enum PointerType
    Mouse
    # A tablet pen tip.
    Pen
    Touch
    # A tablet pen's eraser end.
    Eraser
  end

  # One native input event, in content-view points with a top-left origin.
  # `MouseMove` events also carry the raw movement in `dx`/`dy` (points,
  # positive down), which keeps reporting motion while the pointer is locked.
  #
  # Mouse events carry the pointing device: `pointer_type`, `pressure` (0 to
  # 1; a mouse reports 1 while a button is down), pen `tilt_x`/`tilt_y` in
  # degrees (-90 to 90, positive right and toward the user, as in W3C
  # Pointer Events) and `in_range`. A tablet pen whose pressure or tilt
  # changes without moving reports a zero-delta `MouseMove`, and one that
  # leaves the tablet reports a `MouseMove` with `in_range` false.
  record Event, kind : Kind, key_code : Int32 = 0, modifiers : Modifiers = Modifiers::None,
    button : Int32 = 0, x : Float64 = 0.0, y : Float64 = 0.0, dx : Float64 = 0.0, dy : Float64 = 0.0,
    character : Char? = nil, pointer_type : PointerType = PointerType::Mouse, pressure : Float32 = 0_f32,
    tilt_x : Float32 = 0_f32, tilt_y : Float32 = 0_f32, in_range : Bool = true do
    # What happened. Values match the native bridge.
    enum Kind
      KeyDown   = 1
      KeyUp
      KeyRepeat
      MouseDown
      MouseUp
      MouseMove
      # Scroll by `dx`/`dy` lines; positive `dy` scrolls up.
      Scroll
      # Typed `character`.
      Text
      FocusIn
      FocusOut
      MouseExit
    end
  end

  # The general pasteboard's text. Main thread only.
  def self.clipboard : String?
    pointer = LibAppKit.clipboard_text
    return nil if pointer.null?
    begin
      String.new(pointer)
    ensure
      LibAppKit.free(pointer.as(Void*))
    end
  end

  # Replaces the general pasteboard's text. Main thread only.
  def self.clipboard=(text : String) : String
    LibAppKit.clipboard_set_text(text)
    text
  end

  # Optional macOS host. AppKit operations stay on the process main thread.
  # This is a presentation adapter, not a requirement of the renderer contract.
  class MetalWindow
    @closed = false

    # Yields a Metal window on the process main thread and closes it on block exit.
    #
    # Closing through the title bar sets `#close_requested?`; the window stays
    # open until the block exits.
    def self.open(width : Int32, height : Int32, title : String, *, visible : Bool = true, resizable : Bool = true, &)
      raise "Metal window requires process main thread" unless LibAppKit.main? == 1
      handle = LibAppKit.open_ex(width, height, title, visible ? 1 : 0, resizable ? 1 : 0)
      raise String.new(LibAppKit.error) if handle.null?
      window = new(handle)
      begin
        yield window
      ensure
        window.close
      end
    end

    # Thread-safe signal waking a main thread blocked in `#wait_events`.
    def self.post_empty_event : Nil
      LibAppKit.post_empty_event
    end

    private def initialize(@handle : Void*)
    end

    # Processes pending native events. Returns `false` once the user asked to
    # close the window (the window stays open until `#close`).
    def poll_events : Bool
      check
      result = LibAppKit.poll(@handle)
      raise String.new(LibAppKit.error) if result < 0
      @close_requested = true if result == 0
      result == 1
    end

    # Reports whether the user asked to close the window.
    getter? close_requested = false

    # Overrides the close-requested flag (e.g. `false` to cancel a quit).
    def close_requested=(value : Bool) : Bool
      check
      @close_requested = value
      LibAppKit.set_close_requested(@handle, value ? 1 : 0)
      value
    end

    # Updates the window title bar text.
    def title=(title : String) : String
      check
      LibAppKit.set_title(@handle, title)
      title
    end

    # Applies a cursor shape index (`0=Arrow, 1=Hand, 2=Text, 3=Crosshair,
    # 4=ResizeH, 5=ResizeV, 6=Move, 7=Forbidden, 8=Hidden`).
    def cursor_shape=(shape : Int32) : Int32
      check
      LibAppKit.set_cursor(@handle, shape)
      shape
    end

    # Current OS modifier flags (useful when resyncing on focus regain).
    def current_modifiers : Modifiers
      check
      Modifiers.new(LibAppKit.modifiers(@handle))
    end

    # Native `CAMetalLayer*` attached to the content view.
    def metal_layer : Void*
      return Pointer(Void).null if @closed
      LibAppKit.metal_layer(@handle)
    end

    # Native `NSWindow*` pointer.
    def ns_window : Void*
      return Pointer(Void).null if @closed
      LibAppKit.ns_window(@handle)
    end

    # Native `NSView*` content view pointer.
    def ns_view : Void*
      return Pointer(Void).null if @closed
      LibAppKit.ns_view(@handle)
    end

    # Synchronizes the `CAMetalLayer` backing size and scale factor.
    def sync_layer(width : Int32, height : Int32, scale : Float64) : Nil
      check
      LibAppKit.sync_layer(@handle, width, height, scale)
    end

    # Yields each queued file-drop batch (`{paths, x, y}`) collected since the
    # last poll.
    def each_drop(& : Array(String), Float64, Float64 ->) : Nil
      check
      x = 0.0
      y = 0.0
      loop do
        raw = LibAppKit.next_drop(@handle, pointerof(x), pointerof(y))
        break if raw.null?
        joined = begin
          String.new(raw)
        ensure
          LibAppKit.free(raw.as(Void*))
        end
        paths = joined.split('\n', remove_empty: true)
        yield paths, x, y unless paths.empty?
      end
    end

    # Reports whether `#close` has run.
    def closed? : Bool
      @closed
    end

    # Yields the input events collected by the last `#poll_events`, oldest first.
    def each_event(& : Event ->) : Nil
      check
      while LibAppKit.next_event(@handle, out raw) == 1
        kind = Event::Kind.from_value?(raw.kind) || next
        character = raw.codepoint.zero? ? nil : raw.codepoint.unsafe_chr
        pointer = PointerType.from_value?(raw.pointer_type) || PointerType::Mouse
        yield Event.new(kind, raw.code, Modifiers.new(raw.modifiers), raw.button, raw.x, raw.y, raw.dx, raw.dy, character,
          pointer, raw.pressure, raw.tilt_x, raw.tilt_y, raw.in_range != 0)
      end
    end

    # Translates *event* (an `NSEvent` pointer) as if AppKit had delivered it
    # to this window, queueing the result for `#each_event`. Use it for
    # synthetic events, such as tablet samples built from a `CGEvent`, which
    # the window server delivers without a window.
    def feed(event : Void*) : Nil
      check
      LibAppKit.feed(@handle, event)
    end

    # Blocks for up to *timeout* until a native event arrives.
    def wait_events(timeout : Time::Span) : Nil
      check
      LibAppKit.wait(@handle, timeout.total_seconds)
    end

    # Content size in points (logical units).
    def logical_size : Tuple(Float64, Float64)
      check
      LibAppKit.logical_size(@handle, out width, out height)
      {width, height}
    end

    # Backing pixels per point.
    def scale : Float64
      check
      LibAppKit.scale(@handle)
    end

    # Reports whether the window is the key window.
    def focused? : Bool
      check
      LibAppKit.focused(@handle) == 1
    end

    # Reports whether the window is minimised to the Dock.
    def iconified? : Bool
      check
      LibAppKit.miniaturized(@handle) == 1
    end

    # Shows or hides the window.
    def visible=(visible : Bool) : Bool
      check
      LibAppKit.set_visible(@handle, visible ? 1 : 0)
      visible
    end

    # How the window occupies its screen.
    enum Mode
      # A titled, resizable window.
      Windowed
      # Native full screen, in its own Space (animates).
      Fullscreen
      # An undecorated window over the whole screen, menu bar and Dock hidden.
      Borderless
    end

    # Resizes the content area to *size* points. Ignored outside `Mode::Windowed`.
    def size=(size : Tuple(Int32, Int32)) : Tuple(Int32, Int32)
      check
      LibAppKit.set_size(@handle, size[0], size[1])
      size
    end

    # Sets the smallest content size in points, or removes it with `nil`.
    def min_size=(size : Tuple(Int32, Int32)?) : Tuple(Int32, Int32)?
      check
      LibAppKit.set_min_size(@handle, size.try(&.[0]) || 0, size.try(&.[1]) || 0)
      size
    end

    # Switches between windowed, native full screen and borderless.
    def mode=(mode : Mode) : Mode
      check
      LibAppKit.set_mode(@handle, mode.value)
      mode
    end

    # Synchronizes presentation with the display refresh (`CAMetalLayer#displaySyncEnabled`).
    def vsync=(enabled : Bool) : Bool
      check
      LibAppKit.set_vsync(@handle, enabled ? 1 : 0)
      enabled
    end

    # Hides the cursor and detaches it from the mouse while the window is
    # key; `MouseMove` events keep reporting `dx`/`dy`. The lock lifts while
    # another window has focus and returns with it.
    def pointer_lock=(locked : Bool) : Bool
      check
      LibAppKit.set_pointer_lock(@handle, locked ? 1 : 0)
      locked
    end

    # Framebuffer size in backing pixels. Also resizes the drawable.
    def framebuffer_size : Tuple(Int32, Int32)
      check
      LibAppKit.size(@handle, out width, out height)
      {width, height}
    end

    # A synchronous GPU-to-GPU presentation pass; no pixel readback.
    def present(texture : Metal::Texture)
      check
      raise "Metal texture is closed" if texture.closed?
      if LibAppKit.present(@handle, texture.handle) == 0
        raise String.new(LibAppKit.error)
      end
    end

    # Presents *texture* (an `MTLTexture` pointer) from any thread and
    # returns false on failure (see `#present_error`). It never raises or
    # allocates, so a render thread may call it inside `GC_do_blocking`.
    #
    # Only the window's `CAMetalLayer` is touched (`nextDrawable`, encode,
    # commit and wait), which Core Animation allows off the main thread.
    # Keep calling `#framebuffer_size` on the main thread so the drawable
    # follows resizes. The texture must stay alive for the call.
    def present_from_render_thread(texture : Void*) : Bool
      return false if @closed || texture.null?
      LibAppKit.present(@handle, texture) != 0
    end

    # Returns the message of the last failed `#present_from_render_thread`.
    def present_error : String
      String.new(LibAppKit.error)
    end

    # Closes the window. Repeated calls have no effect.
    def close
      return if @closed
      check
      LibAppKit.close(@handle)
      @closed = true
    end

    private def check
      raise "Metal window is closed" if @closed
      raise "Metal window requires process main thread" unless LibAppKit.main? == 1
    end
  end
end
