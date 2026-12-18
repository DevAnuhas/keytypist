#include <stdint.h>
#include <stddef.h>

// The caller owns the JSON until it calls kt_free_review.
char *kt_review(const uint8_t *bytes, size_t count);
void kt_free_review(char *json);
