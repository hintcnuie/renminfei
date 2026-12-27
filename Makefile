# 《C++创作中国人民飞》—— macOS 原生窗口版
# 主目标：编译窗口版（Objective-C++ / Cocoa + CoreGraphics，无第三方依赖）
# 附带目标：terminal 编译早期终端版；test 自动试玩 5 局；shots 重新生成截图

CXX       ?= clang++
CXXFLAGS  ?= -std=c++11 -O2 -fobjc-arc -Wall -Wextra
LDFLAGS   ?= -framework Cocoa -framework ImageIO -framework AVFoundation
TARGET     = renminfei
TERM_TARGET= renminfei-terminal

all: $(TARGET)

$(TARGET): renminfei.mm
	$(CXX) $(CXXFLAGS) $(LDFLAGS) -o $@ $<

# 早期终端版（termios + ANSI，可选）
terminal: $(TERM_TARGET)

$(TERM_TARGET): renminfei.cpp
	$(CXX) -std=c++11 -O2 -Wall -Wextra -o $@ $<

run: $(TARGET)
	./$(TARGET)

# 自动试玩 5 局，看通关率与用时
test: $(TARGET)
	@for i in 1 2 3 4 5; do ./$(TARGET) --auto; done

# 重新生成三张演示截图
shots: $(TARGET)
	./$(TARGET) --shot-auto 截图-飞行中.png 15
	./$(TARGET) --shot-block 截图-举盾.png
	./$(TARGET) --shot-death 截图-撞机.png
	./$(TARGET) --shot-win 截图-通关.png

clean:
	rm -f $(TARGET) $(TERM_TARGET)

.PHONY: all terminal run test shots clean