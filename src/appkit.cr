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
  fun close = gmt_window_close(window : Void*)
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
    def self.open(width : Int32, height : Int32, title : String, &)
      raise "Metal window requires process main thread" unless LibAppKit.main? == 1
      handle = LibAppKit.open(width, height, title)
      raise String.new(LibAppKit.error) if handle.null?
      window = new(handle)
      begin
        yield window
      ensure
        window.close
      end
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
