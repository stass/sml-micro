/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * hash-table: a table that grows, with integers and with texts as keys.
 *
 * Usage: hash-table [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 38433, or the first result that
 * differs from it, and exits 0 only when every run gave the check
 * value.
 * One iteration fills a table of each kind of key, looks up keys that are
 * there and keys that are not, replaces values, deletes a third of the keys,
 * and takes a checksum of what it finds.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHECK = 38433, KEYS = 500 };

/* A key: an integer, or a text that its entry owns. */
typedef union table_key {
	int number;
	char *text;
} table_key_t;

/* What a table does with its kind of key. */
typedef struct key_kind {
	uint32_t (*hash)(table_key_t key);
	bool (*equal)(table_key_t a, table_key_t b);
	table_key_t (*make)(int i);
	void (*drop)(table_key_t key);
} key_kind_t;

typedef struct entry {
	table_key_t key;
	int value;
	struct entry *next;
} entry_t;

/*
 * A table of buckets, each a list of the entries whose keys hash to it. The
 * number of buckets is a power of two, and doubles when the entries
 * outnumber them.
 */
typedef struct table {
	const key_kind_t *kind;
	entry_t **buckets;
	uint32_t size;
	uint32_t count;
} table_t;

static void *
checked(void *memory)
{
	if (memory == NULL)
		abort();
	return memory;
}

static table_t
new_table(const key_kind_t *kind)
{
	enum { FIRST_SIZE = 8 };

	return (table_t){.kind = kind, .size = FIRST_SIZE,
	    .buckets = checked(calloc(FIRST_SIZE, sizeof(entry_t *)))};
}

static void
free_table(table_t *table)
{
	for (uint32_t i = 0; i < table->size; i++) {
		entry_t *entry = table->buckets[i];

		while (entry != NULL) {
			entry_t *next = entry->next;

			table->kind->drop(entry->key);
			free(entry);
			entry = next;
		}
	}
	free(table->buckets);
}

/* The place that points to the key's entry, or the end of its bucket. */
static entry_t **
place_of(const table_t *table, table_key_t key)
{
	uint32_t bucket = table->kind->hash(key) & (table->size - 1);
	entry_t **place = &table->buckets[bucket];

	while (*place != NULL && !table->kind->equal(key, (*place)->key))
		place = &(*place)->next;
	return place;
}

static void
grow(table_t *table)
{
	uint32_t size = 2 * table->size;
	entry_t **buckets = checked(calloc(size, sizeof(entry_t *)));

	for (uint32_t i = 0; i < table->size; i++) {
		entry_t *entry = table->buckets[i];

		while (entry != NULL) {
			entry_t *next = entry->next;
			entry_t **bucket = &buckets[table->kind->hash(entry->key) &
			    (size - 1)];

			entry->next = *bucket;
			*bucket = entry;
			entry = next;
		}
	}
	free(table->buckets);
	table->buckets = buckets;
	table->size = size;
}

/*
 * Gives the key a value, in place of the one it has if it has one. The table
 * takes the key over.
 */
static void
insert(table_t *table, table_key_t key, int value)
{
	entry_t **place = place_of(table, key);

	if (*place != NULL) {
		table->kind->drop(key);
		(*place)->value = value;
		return;
	}
	*place = checked(malloc(sizeof(entry_t)));
	**place = (entry_t){.key = key, .value = value};
	if (++table->count > table->size)
		grow(table);
}

/* Takes a key and its value out; whether it was there. */
static bool
delete_key(table_t *table, table_key_t key)
{
	entry_t **place = place_of(table, key);
	entry_t *entry = *place;

	if (entry == NULL)
		return false;
	*place = entry->next;
	table->kind->drop(entry->key);
	free(entry);
	table->count--;
	return true;
}

/*
 * The product's high bits, which every bit of the key reaches, are folded
 * into the low ones, which name the bucket.
 */
static uint32_t
hash_number(table_key_t key)
{
	uint32_t product = (uint32_t)key.number * 0x9E3779B9U;

	return product ^ product >> 15;
}

static bool
equal_numbers(table_key_t a, table_key_t b)
{
	return a.number == b.number;
}

static table_key_t
make_number(int i)
{
	return (table_key_t){.number = i * 7919 - 1000000};
}

static void
drop_number(table_key_t key)
{
	(void)key;
}

/* FNV-1a. */
static uint32_t
hash_text(table_key_t key)
{
	uint32_t hash = 0x811C9DC5U;

	for (const char *c = key.text; *c != '\0'; c++)
		hash = (hash ^ (uint8_t)*c) * 0x01000193U;
	return hash;
}

static bool
equal_texts(table_key_t a, table_key_t b)
{
	return strcmp(a.text, b.text) == 0;
}

static table_key_t
make_text(int i)
{
	char text[32];
	int length = snprintf(text, sizeof(text), "sensor/%d/value", i);
	char *copy = checked(malloc((size_t)length + 1));

	memcpy(copy, text, (size_t)length + 1);
	return (table_key_t){.text = copy};
}

static void
drop_text(table_key_t key)
{
	free(key.text);
}

static const key_kind_t numbers = {hash_number, equal_numbers, make_number,
    drop_number};
static const key_kind_t texts = {hash_text, equal_texts, make_text,
    drop_text};

static int
mix(int sum, int x)
{
	return (sum * 31 + x) % 65521;
}

/* Half of the keys it looks up were never inserted. */
static int
look_up(const table_t *table, int sum)
{
	for (int i = 0; i < 2 * KEYS; i++) {
		table_key_t key = table->kind->make(i);
		const entry_t *entry = *place_of(table, key);

		sum = entry != NULL ? mix(sum, entry->value) : sum + 1;
		table->kind->drop(key);
	}
	return sum;
}

/* Works a table of one kind of key. */
static int
work(const key_kind_t *kind, int sum)
{
	table_t table = new_table(kind);

	for (int i = 0; i < KEYS; i++)
		insert(&table, kind->make(i), i);
	sum = look_up(&table, sum);
	for (int i = 0; i < KEYS; i += 5)
		insert(&table, kind->make(i), 3 * i);
	for (int i = 0; i < 2 * KEYS; i += 3) {
		table_key_t key = kind->make(i);

		if (delete_key(&table, key))
			sum++;
		kind->drop(key);
	}
	sum = mix(look_up(&table, sum), (int)table.count);
	free_table(&table);
	return sum;
}

static int
benchmark(void)
{
	return work(&texts, work(&numbers, 0));
}

/*
 * The iteration count: the one argument, a decimal from 1 to INT_MAX, or
 * 1 without one; 0 for anything else, which main refuses.
 */
static int
count_argument(int argc, char *argv[])
{
	char *end;
	long n;

	if (argc == 1)
		return 1;
	if (argc != 2)
		return 0;
	errno = 0;
	n = strtol(argv[1], &end, 10);
	if (errno != 0 || end == argv[1] || *end != '\0' || n < 1 ||
	    n > INT_MAX)
		return 0;
	return (int)n;
}

int
main(int argc, char *argv[])
{
	int iterations = count_argument(argc, argv);
	int result = CHECK;

	if (iterations == 0) {
		fprintf(stderr, "usage: hash-table [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
