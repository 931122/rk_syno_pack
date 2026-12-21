CROSS_COMPILE ?= aarch64-linux-gnu-
ifeq ($(origin CC),default)
CC := $(CROSS_COMPILE)gcc
endif

CFLAGS ?= -O2 -Wall -Wextra

all: rk-ffmpeg-wrapper

rk-ffmpeg-wrapper: rk_ffmpeg_wrapper.c
	$(CC) $(CFLAGS) -o $@ $<

clean:
	rm -f rk-ffmpeg-wrapper
