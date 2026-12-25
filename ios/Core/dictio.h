// The C interface of core/src/ffi.rs.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct DictioPack DictioPack;
typedef struct { uint8_t *ptr; size_t len; } DictioBytes;

DictioPack *dictio_open(int fd, uint64_t offset, size_t len);
DictioBytes dictio_suggest(const DictioPack *pack, const uint8_t *text, size_t len, size_t limit);
DictioBytes dictio_page(const DictioPack *pack, const uint8_t *word, size_t len, bool stay);
DictioBytes dictio_resolve(const DictioPack *pack, const uint8_t *text, size_t len, bool maybe_start);
DictioBytes dictio_rows(const DictioPack *pack, const uint8_t *words, size_t len);
DictioBytes dictio_meta(const DictioPack *pack);
void dictio_free(DictioBytes bytes);
