ifeq ($(shell uname -s),Darwin)
CXX = xcrun clang++
# No exceptions: the bridge links no C++ or Objective-C personality routine.
CXXFLAGS = -std=c++17 -fobjc-arc -fno-exceptions -fno-objc-exceptions -O2 -Wall -Wextra
all: libappkit_bridge.a
window.o: window.mm
	$(CXX) $(CXXFLAGS) -c $< -o $@
libappkit_bridge.a: window.o
	ar rcs $@ $<
else
all:
endif
clean:
	rm -f window.o libappkit_bridge.a
.PHONY: all clean
