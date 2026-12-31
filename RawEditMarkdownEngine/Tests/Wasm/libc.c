// The few functions of the C library that cmark and Embedded Swift ask for, just enough to
// run the check in this folder. A program brings its own.
#include <assert.h>
#include <ctype.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

// Blocks of 16 · 2^n bytes, each size with its own list of free ones.
extern unsigned char __heap_base;
static uintptr_t top;
static void *lists[32];
typedef struct { size_t kind, size; uint64_t pad; } Header;

void *malloc(size_t size) {
	size_t kind = 0;
	while (((size_t)16 << kind) < size) if (++kind > 26) abort();
	if (lists[kind]) {
		void *block = lists[kind];
		lists[kind] = *(void **)block;
		return block;
	}
	if (!top) top = ((uintptr_t)&__heap_base + 15) & ~(uintptr_t)15;
	uintptr_t end = top + sizeof(Header) + ((size_t)16 << kind);
	size_t have = __builtin_wasm_memory_size(0) << 16;
	if (end > have && __builtin_wasm_memory_grow(0, (end - have + 0xFFFFF) >> 16) == (size_t)-1) abort();
	Header *header = (Header *)top;
	header->kind = kind;
	header->size = (size_t)16 << kind;
	top = end;
	return header + 1;
}
void free(void *block) {
	if (!block) return;
	size_t kind = ((Header *)block - 1)->kind;
	*(void **)block = lists[kind];
	lists[kind] = block;
}
void *calloc(size_t count, size_t size) { return memset(malloc(count * size), 0, count * size); }
void *realloc(void *old, size_t size) {
	if (!old) return malloc(size);
	size_t had = ((Header *)old - 1)->size;
	if (size <= had) return old;
	void *new = memcpy(malloc(size), old, had);
	free(old);
	return new;
}
int posix_memalign(void **out, size_t alignment, size_t size) {
	if (alignment > 16) abort();
	*out = malloc(size);
	return 0;
}
_Noreturn void abort(void) { __builtin_trap(); }

void *memcpy(void *to, const void *from, size_t count) { return __builtin_memmove(to, from, count); }
void *memmove(void *to, const void *from, size_t count) {
	unsigned char *t = to;
	const unsigned char *f = from;
	if (t < f) for (size_t i = 0; i < count; i++) t[i] = f[i];
	else for (size_t i = count; i > 0; i--) t[i - 1] = f[i - 1];
	return to;
}
void *memset(void *to, int byte, size_t count) {
	for (size_t i = 0; i < count; i++) ((unsigned char *)to)[i] = (unsigned char)byte;
	return to;
}
int memcmp(const void *a, const void *b, size_t count) {
	const unsigned char *x = a, *y = b;
	for (size_t i = 0; i < count; i++) if (x[i] != y[i]) return x[i] - y[i];
	return 0;
}
void *memchr(const void *in, int byte, size_t count) {
	const unsigned char *x = in;
	for (size_t i = 0; i < count; i++) if (x[i] == (unsigned char)byte) return (void *)(x + i);
	return 0;
}
size_t strlen(const char *text) { size_t n = 0; while (text[n]) n++; return n; }
int strncmp(const char *a, const char *b, size_t count) {
	for (size_t i = 0; i < count; i++) {
		if (a[i] != b[i]) return (unsigned char)a[i] - (unsigned char)b[i];
		if (!a[i]) break;
	}
	return 0;
}
int strcmp(const char *a, const char *b) { return strncmp(a, b, (size_t)-1); }
int tolower(int byte) { return byte >= 'A' && byte <= 'Z' ? byte + 32 : byte; }
int strncasecmp(const char *a, const char *b, size_t count) {
	for (size_t i = 0; i < count; i++) {
		int x = tolower((unsigned char)a[i]), y = tolower((unsigned char)b[i]);
		if (x != y) return x - y;
		if (!x) break;
	}
	return 0;
}
char *strcpy(char *to, const char *from) { return memcpy(to, from, strlen(from) + 1); }
char *strchr(const char *text, int byte) {
	for (;; text++) {
		if (*text == (char)byte) return (char *)text;
		if (!*text) return 0;
	}
}
char *strstr(const char *text, const char *part) {
	size_t count = strlen(part);
	for (; *text; text++) if (!strncmp(text, part, count)) return (char *)text;
	return count ? 0 : (char *)text;
}

// Heap sort: never slow, whatever the order was.
static void swap(char *a, char *b, size_t size) { while (size--) { char c = *a; *a++ = *b; *b++ = c; } }
static void sink(char *base, size_t from, size_t count, size_t size, int (*compare)(const void *, const void *)) {
	for (size_t child; (child = from * 2 + 1) < count; from = child) {
		if (child + 1 < count && compare(base + child * size, base + (child + 1) * size) < 0) child++;
		if (compare(base + from * size, base + child * size) >= 0) return;
		swap(base + from * size, base + child * size, size);
	}
}
void qsort(void *base, size_t count, size_t size, int (*compare)(const void *, const void *)) {
	for (size_t i = count / 2; i > 0; i--) sink(base, i - 1, count, size, compare);
	for (size_t i = count; i > 1; i--) {
		swap(base, (char *)base + (i - 1) * size, size);
		sink(base, 0, i - 1, size, compare);
	}
}
void *bsearch(const void *key, const void *base, size_t count, size_t size, int (*compare)(const void *, const void *)) {
	size_t low = 0, high = count;
	while (low < high) {
		size_t middle = low + (high - low) / 2;
		const char *item = (const char *)base + middle * size;
		int order = compare(key, item);
		if (!order) return (void *)item;
		if (order < 0) high = middle; else low = middle + 1;
	}
	return 0;
}

// Only %d is used on the way to HTML; anything else must not pass unnoticed.
int snprintf(char *to, size_t size, const char *format, ...) {
	va_list values;
	va_start(values, format);
	size_t n = 0;
	for (; *format; format++) {
		char digits[12];
		int count = 0;
		if (*format != '%') {
			digits[count++] = *format;
		} else {
			if (*++format != 'd') abort();
			int value = va_arg(values, int);
			unsigned rest = value < 0 ? 0u - (unsigned)value : (unsigned)value;
			do digits[count++] = (char)('0' + rest % 10); while (rest /= 10);
			if (value < 0) digits[count++] = '-';
		}
		while (count--) { if (n + 1 < size) to[n] = digits[count]; n++; }
	}
	if (size) to[n < size ? n : size - 1] = 0;
	va_end(values);
	return (int)n;
}
int printf(const char *format, ...) { abort(); }
int fprintf(FILE *file, const char *format, ...) { abort(); }
// What clang makes of an fprintf without values.
size_t fwrite(const void *from, size_t size, size_t count, FILE *file) { abort(); }
size_t fread(void *to, size_t size, size_t count, FILE *file) { abort(); }
void arc4random_buf(void *to, size_t count) { memset(to, 0x5A, count); }
