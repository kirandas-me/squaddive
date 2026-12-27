// squaddive-speech: turns recorded phrases into text with Qwen3-ASR, in a process of its own.
//
// Why a separate process: the recogniser is sherpa-onnx, a library SquadDive downloads only when somebody picks this engine. A
// signed app may not load a library signed by someone else, and a gigabyte of model shouldn't live inside the app. So this
// small program loads both, and the app talks to it through pipes: no port is opened, and nobody else can reach it.
//
// Before it loads anything it gives up what it doesn't need: the network, writing files, starting programs, and reading
// the home folder outside the engine's own folder.
//
//   squaddive-speech <engine folder> <threads>
//
// Everything is little-endian. It first writes one reply (empty text: ready). Then, for each request:
//   in:  u32 magic, u32 language bytes, u32 hint bytes, u32 sample count, language, hints, float samples (16 kHz mono)
//   out: u32 status (0 text, 1 error), u32 byte count, UTF-8 text
// It ends when its input closes, so it can't outlive the app.

#include <dlfcn.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "sherpa-onnx-c-api.h"

#define MAGIC 0x31504453u            // "SDP1"
#define MAX_TEXT (64u * 1024u)
#define MAX_SAMPLES (16000u * 120u)  // two minutes

// Deprecated in the headers since 10.8, still what every sandboxed tool on macOS goes through.
extern int sandbox_init(const char *profile, uint64_t flags, char **error);

static int out_fd = -1;

static int read_all(void *into, size_t n) {
    char *p = into;
    while (n > 0) {
        ssize_t r = read(STDIN_FILENO, p, n);
        if (r <= 0) return 0;
        p += r; n -= (size_t)r;
    }
    return 1;
}

static int write_all(const void *from, size_t n) {
    const char *p = from;
    while (n > 0) {
        ssize_t w = write(out_fd, p, n);
        if (w <= 0) return 0;
        p += w; n -= (size_t)w;
    }
    return 1;
}

static int reply(uint32_t status, const char *text) {
    uint32_t head[2] = { status, (uint32_t)strlen(text) };
    return write_all(head, sizeof head) && write_all(text, head[1]);
}

static int fail(const char *why) { reply(1, why); return 1; }

// A path goes into the sandbox profile as a string, so anything that would end the string early is refused.
static int plain(const char *path) { return path[0] == '/' && !strpbrk(path, "\"\\\n"); }

static int lock_down(const char *folder) {
    const char *home = getenv("HOME");
    if (!plain(folder) || !home || !plain(home)) return 0;
    char real_home[PATH_MAX];
    if (!realpath(home, real_home) || !plain(real_home)) return 0;
    char profile[PATH_MAX * 2 + 512];
    snprintf(profile, sizeof profile,
             "(version 1)(allow default)(deny network*)(deny file-write*)(deny process-fork)(deny process-exec*)"
             "(deny file-read-data (subpath \"%s\"))(allow file-read* (subpath \"%s\"))", real_home, folder);
    return sandbox_init(profile, 0, NULL) == 0;
}

int main(int argc, char **argv) {
    // The library prints to standard output now and then; replies go to a copy nobody else writes to.
    out_fd = dup(STDOUT_FILENO);
    dup2(STDERR_FILENO, STDOUT_FILENO);
    if (argc != 3) return fail("usage: squaddive-speech <engine folder> <threads>");
    char folder[PATH_MAX];
    if (!realpath(argv[1], folder)) return fail("The engine's folder is missing.");
    if (!lock_down(folder)) return fail("The speech helper couldn't be isolated, so it didn't start.");

    char lib[PATH_MAX], front[PATH_MAX], enc[PATH_MAX], dec[PATH_MAX], tok[PATH_MAX];
    snprintf(lib, sizeof lib, "%s/lib/libsherpa-onnx-c-api.dylib", folder);
    snprintf(front, sizeof front, "%s/conv_frontend.onnx", folder);
    snprintf(enc, sizeof enc, "%s/encoder.int8.onnx", folder);
    snprintf(dec, sizeof dec, "%s/decoder.int8.onnx", folder);
    snprintf(tok, sizeof tok, "%s/tokenizer", folder);

    void *h = dlopen(lib, RTLD_NOW | RTLD_LOCAL);
    if (!h) return fail(dlerror());
#define LOAD(name) __typeof__(&name) p_##name = (__typeof__(&name))dlsym(h, #name); if (!p_##name) return fail("The speech library is not the expected version.")
    LOAD(SherpaOnnxCreateOfflineRecognizer);
    LOAD(SherpaOnnxCreateOfflineStream);
    LOAD(SherpaOnnxOfflineStreamSetOption);
    LOAD(SherpaOnnxAcceptWaveformOffline);
    LOAD(SherpaOnnxDecodeOfflineStream);
    LOAD(SherpaOnnxGetOfflineStreamResult);
    LOAD(SherpaOnnxDestroyOfflineRecognizerResult);
    LOAD(SherpaOnnxDestroyOfflineStream);

    SherpaOnnxOfflineRecognizerConfig c;
    memset(&c, 0, sizeof c);
    c.feat_config.sample_rate = 16000;
    c.feat_config.feature_dim = 128;
    c.decoding_method = "greedy_search";
    c.model_config.num_threads = atoi(argv[2]) > 0 ? atoi(argv[2]) : 4;
    c.model_config.provider = "cpu";
    c.model_config.tokens = "";
    c.model_config.qwen3_asr.conv_frontend = front;
    c.model_config.qwen3_asr.encoder = enc;
    c.model_config.qwen3_asr.decoder = dec;
    c.model_config.qwen3_asr.tokenizer = tok;
    c.model_config.qwen3_asr.max_total_len = 1024;
    c.model_config.qwen3_asr.max_new_tokens = 400;
    c.model_config.qwen3_asr.temperature = 1e-6f;
    c.model_config.qwen3_asr.top_p = 0.8f;
    c.model_config.qwen3_asr.seed = 42;
    c.model_config.qwen3_asr.hotwords = "";
    const SherpaOnnxOfflineRecognizer *asr = p_SherpaOnnxCreateOfflineRecognizer(&c);
    if (!asr) return fail("The speech model couldn't be opened.");
    if (!reply(0, "")) return 0;

    for (;;) {
        uint32_t head[4];
        if (!read_all(head, sizeof head)) return 0;
        if (head[0] != MAGIC || head[1] > MAX_TEXT || head[2] > MAX_TEXT || head[3] == 0 || head[3] > MAX_SAMPLES) return fail("Bad request.");
        char *language = calloc(head[1] + 1, 1), *hints = calloc(head[2] + 1, 1);
        float *samples = malloc(head[3] * sizeof(float));
        if (!language || !hints || !samples) return fail("Out of memory.");
        if (!read_all(language, head[1]) || !read_all(hints, head[2]) || !read_all(samples, head[3] * sizeof(float))) return 0;

        const SherpaOnnxOfflineStream *s = p_SherpaOnnxCreateOfflineStream(asr);
        int ok = 0;
        if (s) {
            if (language[0]) p_SherpaOnnxOfflineStreamSetOption(s, "language", language);
            if (hints[0]) p_SherpaOnnxOfflineStreamSetOption(s, "hotwords", hints);
            p_SherpaOnnxAcceptWaveformOffline(s, 16000, samples, (int32_t)head[3]);
            p_SherpaOnnxDecodeOfflineStream(asr, s);
            const SherpaOnnxOfflineRecognizerResult *r = p_SherpaOnnxGetOfflineStreamResult(s);
            ok = r ? reply(0, r->text ? r->text : "") : reply(1, "Nothing came back from the speech model.");
            if (r) p_SherpaOnnxDestroyOfflineRecognizerResult(r);
            p_SherpaOnnxDestroyOfflineStream(s);
        } else ok = reply(1, "The speech model couldn't take another phrase.");
        free(language); free(hints); free(samples);
        if (!ok) return 0;
    }
}
