#define _GNU_SOURCE

#include <errno.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#define RK_FFMPEG_BIN "/usr/local/rk_ffmpeg/bin/ffmpeg"

static bool is_query_flag(const char *arg)
{
	const char *flags[] = {
		"-h", "-?", "-help", "--help",
		"-version", "-buildconf",
		"-formats", "-muxers", "-demuxers",
		"-devices", "-codecs", "-decoders", "-encoders",
		"-bsfs", "-protocols", "-filters", "-pix_fmts",
		"-layouts", "-sample_fmts", "-hwaccels", "-license",
		"-L",
	};
	size_t i;

	for (i = 0; i < sizeof(flags) / sizeof(flags[0]); i++) {
		if (!strcmp(arg, flags[i]))
			return true;
	}
	return false;
}

static bool is_vcodec_opt(const char *arg)
{
	return !strcmp(arg, "-c:v") || !strcmp(arg, "-vcodec") ||
	       !strcmp(arg, "-codec:v") || !strcmp(arg, "-c:v:0");
}

static const char *map_hw_encoder(const char *val)
{
	if (!strcmp(val, "h264") || !strcmp(val, "libx264") ||
	    !strcmp(val, "h264_vaapi") || !strcmp(val, "h264_v4l2m2m"))
		return "h264_rkmpp";
	if (!strcmp(val, "hevc") || !strcmp(val, "h265") ||
	    !strcmp(val, "libx265") || !strcmp(val, "hevc_vaapi") ||
	    !strcmp(val, "hevc_v4l2m2m"))
		return "hevc_rkmpp";
	return NULL;
}

static bool is_pipe_input(const char *path)
{
	if (!path)
		return false;
	return !strcmp(path, "-") || !strncmp(path, "pipe:", 5) ||
	       !strncmp(path, "fd:", 3) || !strncmp(path, "rtsp://", 7) ||
	       !strncmp(path, "rtmp://", 7) || !strncmp(path, "udp://", 6) ||
	       !strncmp(path, "tcp://", 6) || !strncmp(path, "http://", 7) ||
	       !strncmp(path, "https://", 8);
}

static bool is_x264_only_opt_with_val(const char *arg)
{
	return !strcmp(arg, "-preset") || !strcmp(arg, "-tune") ||
	       !strcmp(arg, "-x264opts") || !strcmp(arg, "-x264-params") ||
	       !strcmp(arg, "-x265-params") || !strcmp(arg, "-sc_threshold");
}

static int run_and_wait(char **argv)
{
	pid_t pid = fork();

	if (pid < 0)
		return -1;
	if (pid == 0) {
		execv(RK_FFMPEG_BIN, argv);
		_exit(127);
	}
	for (;;) {
		int status = 0;
		pid_t r = waitpid(pid, &status, 0);

		if (r < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		if (WIFEXITED(status))
			return WEXITSTATUS(status);
		if (WIFSIGNALED(status))
			return 128 + WTERMSIG(status);
		return 1;
	}
}

/*
 * Build argument vector for /usr/local/rk_ffmpeg/bin/ffmpeg.
 * If use_hwdec is true and caller didn't specify -hwaccel or input -c:v,
 * injects "-hwaccel rkmpp" before the first "-i".
 * If use_hwenc is true, maps h264/libx264 -> h264_rkmpp and
 * hevc/libx265 -> hevc_rkmpp while adapting libx264-only options.
 */
static char **build_argv(int argc, char **argv, bool use_hwdec, bool use_hwenc,
			 bool allow_drm_prime)
{
	char **out = calloc((size_t)argc + 20, sizeof(char *));
	int o = 0;
	int i;
	int first_i = -1;
	bool has_hwaccel = false;
	bool has_hw_outfmt = false;
	bool has_in_vcodec = false;
	bool has_out_bitrate = false;
	bool has_filter_or_pixfmt = false;
	bool mapped_hwenc = false;
	bool out_is_rkmpp = false;

	if (!out)
		return NULL;

	for (i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "-i") && first_i < 0)
			first_i = i;
		if (!strcmp(argv[i], "-hwaccel"))
			has_hwaccel = true;
		if (!strcmp(argv[i], "-hwaccel_output_format"))
			has_hw_outfmt = true;
		if (first_i < 0 && is_vcodec_opt(argv[i]))
			has_in_vcodec = true;
		if (first_i >= 0) {
			if (!strcmp(argv[i], "-b:v") || !strcmp(argv[i], "-vb"))
				has_out_bitrate = true;
			if (!strcmp(argv[i], "-vf") || !strcmp(argv[i], "-filter:v") ||
			    !strcmp(argv[i], "-filter_complex") ||
			    !strcmp(argv[i], "-pix_fmt"))
				has_filter_or_pixfmt = true;
			if (is_vcodec_opt(argv[i]) && i + 1 < argc) {
				if (use_hwenc && map_hw_encoder(argv[i + 1])) {
					mapped_hwenc = true;
					out_is_rkmpp = true;
				} else if (strstr(argv[i + 1], "_rkmpp")) {
					out_is_rkmpp = true;
				}
			}
		}
	}

	out[o++] = RK_FFMPEG_BIN;

	for (i = 1; i < argc; i++) {
		/* Drop Synology-proprietary flags if present */
		if (!strncmp(argv[i], "-syno_", 6)) {
			if (i + 1 < argc && argv[i + 1][0] != '-')
				i++;
			continue;
		}

		if (use_hwdec && i == first_i && !has_hwaccel && !has_in_vcodec) {
			out[o++] = "-hwaccel";
			out[o++] = "rkmpp";
			if (allow_drm_prime && !has_hw_outfmt &&
			    out_is_rkmpp && !has_filter_or_pixfmt) {
				out[o++] = "-hwaccel_output_format";
				out[o++] = "drm_prime";
			}
		}

		if (mapped_hwenc && i > first_i) {
			if (is_vcodec_opt(argv[i]) && i + 1 < argc) {
				const char *m = map_hw_encoder(argv[i + 1]);

				out[o++] = argv[i];
				out[o++] = (char *)(m ? m : argv[i + 1]);
				i++;
				continue;
			}
			if (is_x264_only_opt_with_val(argv[i])) {
				if (i + 1 < argc)
					i++;
				continue;
			}
			if (!strcmp(argv[i], "-crf") && i + 1 < argc) {
				if (!has_out_bitrate) {
					out[o++] = "-rc_mode";
					out[o++] = "CQP";
					out[o++] = "-qp_init";
					out[o++] = argv[i + 1];
				}
				i++;
				continue;
			}
		}

		out[o++] = argv[i];
	}

	out[o] = NULL;
	return out;
}

int main(int argc, char **argv)
{
	const char *no_hw = getenv("RK_FFMPEG_NO_HW");
	bool hw_allowed = !(no_hw && !strcmp(no_hw, "1"));
	bool is_query = (argc <= 1);
	bool has_input = false;
	bool can_retry = true;
	int i;

	for (i = 1; i < argc; i++) {
		if (is_query_flag(argv[i]))
			is_query = true;
		if (!strcmp(argv[i], "-i") && i + 1 < argc) {
			has_input = true;
			if (is_pipe_input(argv[i + 1]))
				can_retry = false;
		}
		if (!strcmp(argv[i], "-") || !strncmp(argv[i], "pipe:", 5))
			can_retry = false;
	}

	/* Check if Rockchip MPP device is accessible */
	if (hw_allowed && access("/dev/mpp_service", R_OK | W_OK) != 0)
		hw_allowed = false;

	if (is_query || !has_input || !hw_allowed) {
		char **plain = build_argv(argc, argv, false, hw_allowed, false);

		if (!plain)
			return 1;
		execv(RK_FFMPEG_BIN, plain);
		perror("execv " RK_FFMPEG_BIN);
		return 127;
	}

	/* Fast path for streams/pipes that cannot be replayed */
	if (!can_retry) {
		char **hw = build_argv(argc, argv, true, true, true);

		if (!hw)
			return 1;
		execv(RK_FFMPEG_BIN, hw);
		perror("execv " RK_FFMPEG_BIN);
		return 127;
	}

	/* File-based path: try zero-copy RKMPP HW first, fallback to SW decode on error */
	char **hw = build_argv(argc, argv, true, true, true);
	int rc;

	if (!hw)
		return 1;
	rc = run_and_wait(hw);
	free(hw);
	if (rc == 0)
		return 0;

	/* Retry without -hwaccel rkmpp (still maps h264/hevc output to rkmpp if needed) */
	char **sw = build_argv(argc, argv, false, true, false);
	if (!sw)
		return rc;
	execv(RK_FFMPEG_BIN, sw);
	perror("execv " RK_FFMPEG_BIN);
	return 127;
}
