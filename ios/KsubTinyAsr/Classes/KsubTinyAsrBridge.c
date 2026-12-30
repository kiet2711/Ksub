#include "KsubTinyAsrBridge.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__APPLE__)
#include <dispatch/dispatch.h>
#include <sys/sysctl.h>
#endif

#ifdef KSUB_TINYASR_LINKED
#include "tinyasr.h"
#include "tinylid.h"
#endif

static void ksub_write_err(char *err, size_t err_len, const char *msg) {
    if (err == NULL || err_len == 0) return;
    snprintf(err, err_len, "%s", msg != NULL ? msg : "Unknown error");
}

uint32_t ksub_tinyasr_perf_cores(void) {
#if defined(__APPLE__)
    int32_t perf = 0;
    size_t size = sizeof(perf);
    if (sysctlbyname("hw.perflevel0.physicalcpu", &perf, &size, NULL, 0) == 0 && perf > 0) {
        return (uint32_t)(perf > 8 ? 8 : perf);
    }
    int32_t phys = 0;
    size = sizeof(phys);
    if (sysctlbyname("hw.physicalcpu", &phys, &size, NULL, 0) == 0 && phys > 0) {
        return (uint32_t)(phys > 4 ? 4 : phys);
    }
#endif
    return 2;
}

#ifdef KSUB_TINYASR_LINKED

static void ksub_gcd_parallel_for(void *user, size_t n, tinyasr_task task, void *ctx) {
    (void)user;
    if (n == 0 || task == NULL) return;
#if defined(__APPLE__)
    dispatch_apply_f(n, DISPATCH_APPLY_AUTO, ctx, task);
#else
    for (size_t i = 0; i < n; i++) {
        task(ctx, i);
    }
#endif
}

static uint8_t *ksub_read_all_bytes(const char *path, size_t *out_len) {
    if (path == NULL || out_len == NULL) return NULL;
    FILE *fp = fopen(path, "rb");
    if (fp == NULL) return NULL;
    if (fseek(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return NULL;
    }
    long sz = ftell(fp);
    if (sz <= 0) {
        fclose(fp);
        return NULL;
    }
    if (fseek(fp, 0, SEEK_SET) != 0) {
        fclose(fp);
        return NULL;
    }
    uint8_t *buf = (uint8_t *)malloc((size_t)sz);
    if (buf == NULL) {
        fclose(fp);
        return NULL;
    }
    size_t nread = fread(buf, 1, (size_t)sz, fp);
    fclose(fp);
    if (nread != (size_t)sz) {
        free(buf);
        return NULL;
    }
    *out_len = (size_t)sz;
    return buf;
}

int32_t ksub_tinyasr_is_linked(void) {
    return 1;
}

uint32_t ksub_tinyasr_version(void) {
    return tinyasr_version();
}

void *ksub_tinyasr_load_file(
    const char *asr_path,
    const char *vad_path,
    char *err,
    size_t err_len
) {
    tinyasr_models *m = tinyasr_load_file(asr_path, vad_path, err, err_len);
    if (m != NULL) {
        uint32_t cores = ksub_tinyasr_perf_cores();
        if (cores > 1) {
            tinyasr_set_parallel_for(m, ksub_gcd_parallel_for, NULL, cores);
        }
    }
    return (void *)m;
}

void ksub_tinyasr_free(void *models) {
    tinyasr_free((tinyasr_models *)models);
}

uint32_t ksub_tinyasr_lang_count(const void *models) {
    return tinyasr_lang_count((const tinyasr_models *)models);
}

const char *ksub_tinyasr_lang(const void *models, uint32_t index) {
    return tinyasr_lang((const tinyasr_models *)models, index);
}

void *ksub_tinyasr_file_new(
    const void *models,
    const char *lang,
    uint32_t beam,
    char *err,
    size_t err_len
) {
    return (void *)tinyasr_file_new((const tinyasr_models *)models, lang, beam, err, err_len);
}

void ksub_tinyasr_file_set_context(
    void *file_ctx,
    const char *title,
    const char *description,
    const char *caption,
    float score
) {
    tinyasr_file_set_context((tinyasr_file *)file_ctx, title, description, caption, score);
}

void ksub_tinyasr_file_push(void *file_ctx, const float *pcm, size_t n) {
    tinyasr_file_push((tinyasr_file *)file_ctx, pcm, n);
}

void ksub_tinyasr_file_finish(void *file_ctx) {
    tinyasr_file_finish((tinyasr_file *)file_ctx);
}

const char *ksub_tinyasr_file_lang(const void *file_ctx) {
    return tinyasr_file_lang((const tinyasr_file *)file_ctx);
}

const char *ksub_tinyasr_file_next(void *file_ctx) {
    return tinyasr_file_next((tinyasr_file *)file_ctx);
}

float ksub_tinyasr_file_progress(const void *file_ctx) {
    return tinyasr_file_progress((const tinyasr_file *)file_ctx);
}

float ksub_tinyasr_file_position(const void *file_ctx) {
    return tinyasr_file_position((const tinyasr_file *)file_ctx);
}

void ksub_tinyasr_file_free(void *file_ctx) {
    tinyasr_file_free((tinyasr_file *)file_ctx);
}

void *ksub_tinylid_load_file(
    const char *lid_path,
    const char *vad_path,
    char *err,
    size_t err_len
) {
    size_t lid_len = 0;
    uint8_t *lid_buf = ksub_read_all_bytes(lid_path, &lid_len);
    if (lid_buf == NULL) {
        ksub_write_err(err, err_len, "Cannot read tinylid.bin");
        return NULL;
    }
    TinylidModel *lid = tinylid_load(lid_buf, lid_len);
    free(lid_buf);
    if (lid == NULL) {
        ksub_write_err(err, err_len, "Invalid tinylid model file");
        return NULL;
    }
    uint32_t cores = ksub_tinyasr_perf_cores();
    if (cores > 1) {
        tinylid_set_parallel_for(lid, ksub_gcd_parallel_for, NULL, cores);
    }
    if (vad_path != NULL && vad_path[0] != '\0') {
        size_t vad_len = 0;
        uint8_t *vad_buf = ksub_read_all_bytes(vad_path, &vad_len);
        if (vad_buf != NULL) {
            tinylid_set_vad(lid, vad_buf, vad_len);
            free(vad_buf);
        }
    }
    return (void *)lid;
}

int32_t ksub_tinylid_detect(
    const void *lid_model,
    const float *pcm,
    size_t n,
    const char *candidates,
    char *lang_out,
    size_t lang_len,
    float *prob_out
) {
    return tinylid_detect((const TinylidModel *)lid_model, pcm, n, candidates, lang_out, lang_len, prob_out);
}

void ksub_tinylid_free(void *lid_model) {
    tinylid_free((TinylidModel *)lid_model);
}

#else

int32_t ksub_tinyasr_is_linked(void) { return 0; }
uint32_t ksub_tinyasr_version(void) { return 0; }

void *ksub_tinyasr_load_file(
    const char *asr_path,
    const char *vad_path,
    char *err,
    size_t err_len
) {
    (void)asr_path;
    (void)vad_path;
    ksub_write_err(err, err_len, "libtinyasr.a chưa được biên dịch vào bản build iOS này.");
    return NULL;
}

void ksub_tinyasr_free(void *models) { (void)models; }
uint32_t ksub_tinyasr_lang_count(const void *models) { (void)models; return 0; }
const char *ksub_tinyasr_lang(const void *models, uint32_t index) { (void)models; (void)index; return NULL; }

void *ksub_tinyasr_file_new(
    const void *models,
    const char *lang,
    uint32_t beam,
    char *err,
    size_t err_len
) {
    (void)models;
    (void)lang;
    (void)beam;
    ksub_write_err(err, err_len, "libtinyasr.a chưa được biên dịch vào bản build iOS này.");
    return NULL;
}

void ksub_tinyasr_file_set_context(
    void *file_ctx,
    const char *title,
    const char *description,
    const char *caption,
    float score
) {
    (void)file_ctx; (void)title; (void)description; (void)caption; (void)score;
}

void ksub_tinyasr_file_push(void *file_ctx, const float *pcm, size_t n) { (void)file_ctx; (void)pcm; (void)n; }
void ksub_tinyasr_file_finish(void *file_ctx) { (void)file_ctx; }
const char *ksub_tinyasr_file_lang(const void *file_ctx) { (void)file_ctx; return NULL; }
const char *ksub_tinyasr_file_next(void *file_ctx) { (void)file_ctx; return NULL; }
float ksub_tinyasr_file_progress(const void *file_ctx) { (void)file_ctx; return -1.0f; }
float ksub_tinyasr_file_position(const void *file_ctx) { (void)file_ctx; return -1.0f; }
void ksub_tinyasr_file_free(void *file_ctx) { (void)file_ctx; }

void *ksub_tinylid_load_file(
    const char *lid_path,
    const char *vad_path,
    char *err,
    size_t err_len
) {
    (void)lid_path;
    (void)vad_path;
    ksub_write_err(err, err_len, "libtinyasr.a chưa được biên dịch vào bản build iOS này.");
    return NULL;
}

int32_t ksub_tinylid_detect(
    const void *lid_model,
    const float *pcm,
    size_t n,
    const char *candidates,
    char *lang_out,
    size_t lang_len,
    float *prob_out
) {
    (void)lid_model; (void)pcm; (void)n; (void)candidates; (void)prob_out;
    if (lang_out != NULL && lang_len > 0) lang_out[0] = '\0';
    return -1;
}

void ksub_tinylid_free(void *lid_model) { (void)lid_model; }

#endif
