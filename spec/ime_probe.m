#import <AppKit/AppKit.h>

bool garnet_test_marks(void *ptr) {
    @autoreleasepool {
        NSView *view = (__bridge NSView *)ptr;
        if (![view conformsToProtocol:@protocol(NSTextInputClient)]) return false;
        id<NSTextInputClient> client = (id)view;
        NSRange current = NSMakeRange(NSNotFound, 0);
        [client setMarkedText:@"に" selectedRange:NSMakeRange(1,0) replacementRange:current];
        [client setMarkedText:[[NSAttributedString alloc] initWithString:@"にほん"]
                selectedRange:NSMakeRange(3,0) replacementRange:current];
        if (!client.hasMarkedText || client.markedRange.length != 3 || client.selectedRange.location != 3)
            return false;
        NSRect rect = [client firstRectForCharacterRange:client.markedRange actualRange:NULL];
        NSRect local = [view convertRect:[view.window convertRectFromScreen:rect] fromView:nil];
        if (!NSEqualRects(local, NSMakeRect(24, 90, 2, 18))) return false;
        [client insertText:[[NSAttributedString alloc] initWithString:@"日本"] replacementRange:current];
        if (client.hasMarkedText) return false;
        [client setMarkedText:@"候補" selectedRange:NSMakeRange(2,0) replacementRange:current];
        [client setMarkedText:@"" selectedRange:NSMakeRange(0,0) replacementRange:current];
        [client setMarkedText:@"🌊" selectedRange:NSMakeRange(2,0) replacementRange:current];
        if (client.markedRange.length != 2) return false;
        [client unmarkText];
        [client unmarkText];
        return !client.hasMarkedText;
    }
}

void garnet_test_begin_mark(void *ptr) {
    @autoreleasepool {
        id<NSTextInputClient> client = (__bridge id<NSTextInputClient>)ptr;
        [client setMarkedText:@"かり" selectedRange:NSMakeRange(2, 0) replacementRange:NSMakeRange(NSNotFound, 0)];
        [client setMarkedText:@"い" selectedRange:NSMakeRange(1, 0) replacementRange:NSMakeRange(1, 1)];
    }
}

void *garnet_test_return_key(void *ptr, bool down) {
    @autoreleasepool {
        NSView *view = (__bridge NSView *)ptr;
        NSEvent *key = [NSEvent keyEventWithType:down ? NSEventTypeKeyDown : NSEventTypeKeyUp
             location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:view.window.windowNumber
             context:nil characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36];
        return (__bridge_retained void *)key;
    }
}
void garnet_test_release_key(void *key) { CFRelease(key); }
