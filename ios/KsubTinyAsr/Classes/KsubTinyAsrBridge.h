#ifndef KSUB_TINYASR_BRIDGE_H
#define KSUB_TINYASR_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Returns 1 if libtinyasr.a is statically linked into this build, 0 otherwise.
int32_t ksub_tinyasr_is_linked(void);

/// Returns tinyasr_version() when linked, or 0 otherwise.
uint32_t ksub_tinyasr_version(void);

/// Returns the detected iOS performance-core count used for Apple GCD parallel_for.
uint32_t ksub_tinyasr_perf_cores(void);

/// Loads recognizer (.tzf) and Silero VAD (.onnx) from disk and binds Apple GCD parallel_for.
void *ksub_tinyasr_load_file(
    const char *asr_path,
    const char *vad_path,
    char *err,
    size_t err_len
);

void ksub_tinyasr_free(void *models);

uint32_t ksub_tinyasr_lang_count(const void *models);
const char *ksub_tinyasr_lang(const void *models, uint32_t index);

void *ksub_tinyasr_file_new(
    const void *models,
    const char *lang,
    uint32_t beam,
    char *err,
    size_t err_len
);

void ksub_tinyasr_file_set_context(
    void *file_ctx,
    const char *title,
    const char *description,
    const char *caption,
    float score
);

void ksub_tinyasr_file_push(void *file_ctx, const float *pcm, size_t n);
void ksub_tinyasr_file_finish(void *file_ctx);
const char *ksub_tinyasr_file_lang(const void *file_ctx);
const char *ksub_tinyasr_file_next(void *file_ctx);
float ksub_tinyasr_file_progress(const void *file_ctx);
float ksub_tinyasr_file_position(const void *file_ctx);
void ksub_tinyasr_file_free(void *file_ctx);

/// Loads tinylid.bin + optional silero_vad.onnx and configures Apple GCD parallel_for.
void *ksub_tinylid_load_file(
    const char *lid_path,
    const char *vad_path,
    char *err,
    size_t err_len
);

int32_t ksub_tinylid_detect(
    const void *lid_model,
    const float *pcm,
    size_t n,
    const char *candidates,
    char *lang_out,
    size_t lang_len,
    float *prob_out
);

void ksub_tinylid_free(void *lid_model);

#ifdef __cplusplus
}
#endif

#endif
