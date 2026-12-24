require "spec"
require "../src/appkit"

@[Link(ldflags: "-fobjc-arc '#{__DIR__}/ime_probe.m'")]
lib IMEProbe
  fun marks = garnet_test_marks(view : Void*) : Bool
  fun begin_mark = garnet_test_begin_mark(view : Void*)
  fun return_key = garnet_test_return_key(view : Void*, down : Bool) : Void*
  fun release_key = garnet_test_release_key(key : Void*)
end

describe AppKit::MetalWindow do
  it "places the candidate window at the caret and keeps evolving previews separate from commits" do
    AppKit::MetalWindow.open(200, 140, "Input method", visible: false) do |window|
      window.text_input_rect = {24, 32, 2, 18}
      IMEProbe.marks(window.ns_view).should be_true
      previews = [] of String
      committed = [] of Char
      window.each_event do |event|
        next unless event.kind.text?
        event.preedit.try { |text| previews << text }
        event.character.try { |char| committed << char }
      end
      previews.should eq(["に", "にほん", "", "候補", "", "🌊", ""])
      committed.join.should eq("日本🌊")
      window.text_input_rect = nil
    end
  end
end

it "keeps candidate confirmation out of the form and restores Return outside composition" do
  AppKit::MetalWindow.open(200, 140, "Confirm candidate", visible: false) do |window|
    window.text_input_rect = {20, 24, 1, 18}
    IMEProbe.begin_mark(window.ns_view)
    press = -> {
      [true, false].each do |down|
        key = IMEProbe.return_key(window.ns_view, down)
        window.feed(key)
        IMEProbe.release_key(key)
      end
    }
    press.call
    window.text_input_rect = nil
    previews = [] of String
    window.each_event do |event|
      event.kind.key_down?.should be_false
      event.kind.key_up?.should be_false
      event.preedit.try { |text| previews << text }
    end
    previews.should eq(["かり", "かい", ""])
    press.call
    keys = [] of AppKit::Event::Kind
    window.each_event { |event| keys << event.kind }
    keys.should eq([AppKit::Event::Kind::KeyDown, AppKit::Event::Kind::KeyUp])
  end
end
