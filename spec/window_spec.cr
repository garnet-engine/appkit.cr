require "spec"
require "../src/appkit"

describe AppKit::MetalWindow do
  it "opens hidden windows, exposes native handles, cursors, title, close override, and wakeups" do
    AppKit::MetalWindow.open(200, 140, "Hidden AppKit", visible: false, resizable: true) do |window|
      window.closed?.should be_false
      window.metal_layer.null?.should be_false
      window.ns_window.null?.should be_false
      window.ns_view.null?.should be_false

      window.title = "Renamed AppKit"
      window.cursor_shape = 1
      window.cursor_shape = 0
      lw, lh = window.logical_size
      lw.should eq 200.0
      lh.should eq 140.0
      fb_w, fb_h = window.framebuffer_size
      window.sync_layer(fb_w, fb_h, window.scale)

      window.configure_unified_titlebar(44.0)
      window.dark_appearance = true
      window.dark_appearance = false
      window.on_live_resize { window.sync_layer(fb_w, fb_h, window.scale) }
      window.clear_live_resize
      window.clear_live_resize
      window.closed?.should be_false

      window.close_requested = true
      window.close_requested?.should be_true
      window.poll_events.should be_false
      window.close_requested = false
      window.close_requested?.should be_false

      AppKit::MetalWindow.post_empty_event
      window.poll_events.should be_true
      window.each_drop { |_paths, _x, _y| }
    end
  end
end
