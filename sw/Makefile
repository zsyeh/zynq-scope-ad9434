CC      ?= gcc
CFLAGS  ?= -O2 -Wall -Wextra -Iinclude
LDFLAGS ?= -lm

TARGET  := scope_net_server
SRCS    := src/scope_driver.c src/scope_net_server.c

.PHONY: all clean

all: $(TARGET)

$(TARGET): $(SRCS) include/scope_regs.h include/scope_driver.h
	$(CC) $(CFLAGS) -o $@ $(SRCS) $(LDFLAGS)

clean:
	rm -f $(TARGET)
