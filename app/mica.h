#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct { uint32_t start, len, prefix, leaf, aux; uint8_t kind, level, quote, indent, marker, flags, callout, pad; } MicaLine;
typedef struct { uint32_t start, len, open, close, info, info_len; uint8_t kind, arg, pad[2]; } MicaSpan;
typedef struct { uint32_t start, len, info, info_len; } MicaLeaf;
typedef struct { uint64_t hash; uint32_t start, len, line0, lines, span0, spans; } MicaChunk;
typedef struct {
  const MicaLine *lines; const MicaSpan *spans; const MicaLeaf *leaves; const MicaChunk *chunks; const uint8_t *blob;
  uint32_t n_lines, n_spans, n_leaves, n_chunks; void *owner;
} MicaDoc;
typedef struct { uint8_t *ptr; size_t len, cap; } MicaBuf;

MicaDoc mica_parse(const uint8_t *p, size_t n);
void mica_doc_free(MicaDoc d);
MicaBuf mica_scan(const uint8_t *p, size_t n);
MicaBuf mica_search(const uint8_t *p, size_t n, size_t limit);
void mica_buf_free(MicaBuf b);
MicaBuf mica_tasks(const uint8_t *p, size_t n);
MicaBuf mica_vault_enter(const uint8_t *p, size_t n, const uint8_t *proof, size_t m);
void mica_vault_leave(void);
MicaBuf mica_seal(const uint8_t *p, size_t n);
MicaBuf mica_open(const uint8_t *p, size_t n);
