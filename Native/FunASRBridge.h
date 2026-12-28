#pragma once
#include <stdbool.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
void * funasr_create(const char * encoder, const char * llm, bool gpu);
const char * funasr_transcribe(void * handle, const float * samples, int count);
const char * funasr_error(void);
const char * funasr_backend_info(void * handle);
void funasr_destroy(void * handle);
#ifdef __cplusplus
}
#endif
