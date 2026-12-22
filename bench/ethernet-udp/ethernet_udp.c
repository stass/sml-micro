/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * ethernet-udp: a station that answers UDP datagrams, from the Ethernet
 * frame up.
 *
 * Usage: ethernet-udp [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value -1338597408, or the first result that
 * differs from it, and exits 0 only when every run gave the check value. One
 * iteration makes 18 frames, 8 sound and 10 with something wrong or unusual,
 * takes them 10 times and gives a checksum of the answers and of the reasons
 * for refusing the others.
 */

#include <errno.h>
#include <limits.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { CHECK = -1338597408 };

/* Big-endian fields. */

static unsigned int
get16(const uint8_t *p)
{
	return (unsigned int)p[0] << 8 | p[1];
}

static uint32_t
get32(const uint8_t *p)
{
	return (uint32_t)get16(p) << 16 | get16(p + 2);
}

static void
put16(uint8_t *p, unsigned int x)
{
	p[0] = (uint8_t)(x >> 8);
	p[1] = (uint8_t)x;
}

static void
put32(uint8_t *p, uint32_t x)
{
	put16(p, x >> 16);
	put16(p + 2, x & 0xFFFF);
}

/* The headers: lengths, and the offsets of the fields that are used. */
enum {
	MAC_BYTES = 6,
	ETHERNET_BYTES = 14,
	ETHERNET_SOURCE = 6,
	ETHERNET_TYPE = 12,
	ETHERNET_LEAST = 60,	/* a frame without its check sequence */
	TYPE_IPV4 = 0x0800,

	IPV4_BYTES = 20,	/* without options */
	IPV4_LENGTH = 2,
	IPV4_FRAGMENT = 6,
	IPV4_TTL = 8,
	IPV4_PROTOCOL = 9,
	IPV4_CHECK = 10,
	IPV4_SOURCE = 12,
	IPV4_TARGET = 16,
	DONT_FRAGMENT = 0x4000,
	FRAGMENT_MASK = 0x3FFF,	/* more fragments, and the offset */
	PROTOCOL_UDP = 17,

	UDP_BYTES = 8,
	UDP_TARGET = 2,
	UDP_LENGTH = 4,
	UDP_CHECK = 6,

	COUNT_BYTES = 4		/* the count at the front of every payload */
};

/*
 * The internet checksum of RFC 1071: the ones' complement of the ones'
 * complement sum of the 16-bit words. sum_bytes adds the words of a run of
 * bytes to a sum, an odd last byte as the high byte of a word; sums are
 * folded to 16 bits only at the end, which leaves room for more than any
 * frame holds.
 */
static uint32_t
sum_bytes(const uint8_t *p, size_t size, uint32_t sum)
{
	for (; size >= 2; p += 2, size -= 2)
		sum += get16(p);
	return size == 0 ? sum : sum + (uint32_t)(p[0] << 8);
}

static uint32_t
add_word(uint32_t x, uint32_t sum)
{
	return sum + (x >> 16) + (x & 0xFFFF);
}

static unsigned int
fold(uint32_t sum)
{
	while (sum > 0xFFFF)
		sum = (sum >> 16) + (sum & 0xFFFF);
	return sum;
}

/* A run of bytes that holds its own checksum adds up to this. */
enum { SOUND = 0xFFFF };

static unsigned int
checksum(uint32_t sum)
{
	return 0xFFFF - fold(sum);
}

/*
 * The sum of what a UDP checksum covers beside the datagram: the two
 * internet addresses, the protocol and the length.
 */
static uint32_t
sum_pseudo_header(uint32_t source, uint32_t target, unsigned int length)
{
	return add_word(source, add_word(target, PROTOCOL_UDP + length));
}

/* An address: the station's on its link, its internet address and a port. */
typedef struct address {
	uint8_t mac[MAC_BYTES];
	uint32_t ip;
	uint16_t port;
} address_t;

/*
 * More than the longest frame of the benchmark, and than its answer, which can
 * be longer than the request by a count.
 */
enum { FRAME_LIMIT = 256 };

typedef struct frame {
	size_t size;
	uint8_t bytes[FRAME_LIMIT];
} frame_t;

/*
 * Makes the frame that carries count and the size bytes of data in a UDP
 * datagram, padded to the 60 bytes an Ethernet frame has at least. The IPv4
 * header has option_bytes of options, a multiple of 4.
 */
static void
make_frame(frame_t *frame, const address_t *from, const address_t *to,
    const uint8_t *options, size_t option_bytes, uint32_t count,
    const uint8_t *data, size_t size)
{
	unsigned int length = (unsigned int)(UDP_BYTES + COUNT_BYTES + size);
	size_t header = IPV4_BYTES + option_bytes;
	size_t whole = ETHERNET_BYTES + header + length;
	uint8_t *ip = frame->bytes + ETHERNET_BYTES;
	uint8_t *udp = ip + header;
	unsigned int check;

	if (whole > FRAME_LIMIT)
		abort();
	memcpy(frame->bytes, to->mac, MAC_BYTES);
	memcpy(frame->bytes + ETHERNET_SOURCE, from->mac, MAC_BYTES);
	put16(frame->bytes + ETHERNET_TYPE, TYPE_IPV4);

	memset(ip, 0, IPV4_BYTES);
	ip[0] = (uint8_t)(4 << 4 | header / 4);
	put16(ip + IPV4_LENGTH, (unsigned int)header + length);
	put16(ip + IPV4_FRAGMENT, DONT_FRAGMENT);
	ip[IPV4_TTL] = 64;
	ip[IPV4_PROTOCOL] = PROTOCOL_UDP;
	put32(ip + IPV4_SOURCE, from->ip);
	put32(ip + IPV4_TARGET, to->ip);
	if (option_bytes != 0)
		memcpy(ip + IPV4_BYTES, options, option_bytes);
	put16(ip + IPV4_CHECK, checksum(sum_bytes(ip, header, 0)));

	put16(udp, from->port);
	put16(udp + UDP_TARGET, to->port);
	put16(udp + UDP_LENGTH, length);
	put32(udp + UDP_BYTES, count);
	if (size != 0)
		memcpy(udp + UDP_BYTES + COUNT_BYTES, data, size);
	check = checksum(sum_bytes(data, size, add_word(count,
	    sum_pseudo_header(from->ip, to->ip, length) + from->port +
	    to->port + length)));
	/* A checksum of 0 says that there is none, so 0 goes as its other form. */
	put16(udp + UDP_CHECK, check == 0 ? 0xFFFF : check);

	frame->size = whole;
	if (whole < ETHERNET_LEAST) {
		memset(frame->bytes + whole, 0, ETHERNET_LEAST - whole);
		frame->size = ETHERNET_LEAST;
	}
}

typedef enum {
	ANSWER,
	SHORT,		/* ends inside a header */
	NOT_OURS,	/* for another station or port */
	WRONG_TYPE,	/* not a whole UDP datagram over IPv4 */
	BAD_LENGTH,	/* a length field that cannot be true */
	BAD_CHECKSUM
} outcome_t;

/*
 * The three layers. Each takes its header off and hands the rest to the
 * next; the answer to a datagram is its payload behind the count of the
 * answers so far, sent back to where it came from. peer collects that address:
 * take_frame sets its mac, take_packet its ip and take_datagram its port.
 */

static outcome_t
take_datagram(const address_t *host, address_t *peer, const uint8_t *udp,
    size_t size, uint32_t count, frame_t *answer)
{
	unsigned int length;

	if (size < UDP_BYTES)
		return SHORT;
	if (get16(udp + UDP_TARGET) != host->port)
		return NOT_OURS;
	length = get16(udp + UDP_LENGTH);
	if (length < UDP_BYTES || length > size)
		return BAD_LENGTH;
	if (get16(udp + UDP_CHECK) != 0 &&
	    fold(sum_bytes(udp, length,
	    sum_pseudo_header(peer->ip, host->ip, length))) != SOUND)
		return BAD_CHECKSUM;
	peer->port = (uint16_t)get16(udp);
	make_frame(answer, host, peer, NULL, 0, count, udp + UDP_BYTES,
	    length - UDP_BYTES);
	return ANSWER;
}

static outcome_t
take_packet(const address_t *host, address_t *peer, const uint8_t *ip,
    size_t size, uint32_t count, frame_t *answer)
{
	size_t header, length;

	if (size < IPV4_BYTES)
		return SHORT;
	if (ip[0] >> 4 != 4 || ip[IPV4_PROTOCOL] != PROTOCOL_UDP ||
	    (get16(ip + IPV4_FRAGMENT) & FRAGMENT_MASK) != 0)
		return WRONG_TYPE;
	if (get32(ip + IPV4_TARGET) != host->ip)
		return NOT_OURS;
	header = (size_t)(ip[0] & 0xF) * 4;
	length = get16(ip + IPV4_LENGTH);
	if (header < IPV4_BYTES || length < header || length > size)
		return BAD_LENGTH;
	if (fold(sum_bytes(ip, header, 0)) != SOUND)
		return BAD_CHECKSUM;
	peer->ip = get32(ip + IPV4_SOURCE);
	return take_datagram(host, peer, ip + header, length - header, count,
	    answer);
}

static outcome_t
take_frame(const address_t *host, const frame_t *frame, uint32_t count,
    frame_t *answer)
{
	address_t peer;

	if (frame->size < ETHERNET_BYTES)
		return SHORT;
	if (memcmp(frame->bytes, host->mac, MAC_BYTES) != 0)
		return NOT_OURS;
	if (get16(frame->bytes + ETHERNET_TYPE) != TYPE_IPV4)
		return WRONG_TYPE;
	memcpy(peer.mac, frame->bytes + ETHERNET_SOURCE, MAC_BYTES);
	return take_packet(host, &peer, frame->bytes + ETHERNET_BYTES,
	    frame->size - ETHERNET_BYTES, count, answer);
}

/*
 * The addresses are of the ranges set aside for documentation and for local
 * use.
 */
static const address_t host_address = {
	{ 0x02, 0, 0, 0, 0, 0x01 }, 0xC0000201, 7
};
static const address_t peer_address = {
	{ 0x02, 0, 0, 0, 0, 0xFE }, 0xC6336417, 49152
};

/*
 * Makes the nth sound frame: 24 n bytes of data and one more when n is odd,
 * and IPv4 options in every third. The data are words of a linear
 * congruential generator, the last word first.
 */
static void
make_request(frame_t *frame, unsigned int n)
{
	static const uint8_t options[] = { 1, 1, 1, 0 };
	uint8_t data[FRAME_LIMIT];
	size_t size = (size_t)24 * n;
	uint32_t x = n;

	if (size >= FRAME_LIMIT)
		abort();
	for (size_t i = size; i != 0; i -= 4) {
		put32(data + i - 4, x);
		x = x * 1664525 + 1013904223;
	}
	if (n % 2 == 1)
		data[size++] = 0xA5;
	make_frame(frame, &peer_address, &host_address, options,
	    n % 3 == 2 ? sizeof(options) : 0, n, data, size);
}

/* A frame made from request 4: cut to a size, or with another word in it. */

static void
cut(frame_t *frame, size_t size)
{
	make_request(frame, 4);
	frame->size = size;
}

static void
patch(frame_t *frame, size_t position, unsigned int word)
{
	make_request(frame, 4);
	put16(frame->bytes + position, word);
}

enum { FRAMES = 18 };

static void
make_frames(frame_t frames[FRAMES])
{
	for (unsigned int n = 0; n < 5; n++)
		make_request(&frames[n], n);
	cut(&frames[5], 10);			/* inside the Ethernet header */
	cut(&frames[6], 30);			/* inside the IPv4 header */
	patch(&frames[7], 4, 2);		/* another station */
	patch(&frames[8], 12, 0x0806);		/* not IPv4 */
	make_request(&frames[9], 5);
	patch(&frames[10], 22, 0x4006);		/* TCP */
	patch(&frames[11], 16, 1400);		/* a packet longer than its frame */
	patch(&frames[12], 24, 0);		/* a wrong IPv4 checksum */
	make_request(&frames[13], 6);
	patch(&frames[14], 38, 7);		/* a datagram shorter than its header */
	patch(&frames[15], 50, 0);		/* damaged data */
	patch(&frames[16], 40, 0);		/* no UDP checksum */
	make_request(&frames[17], 7);
}

static uint32_t
mix(uint32_t sum, uint32_t x)
{
	return sum * 31 + x;
}

static uint32_t
mix_bytes(const uint8_t *p, size_t size, uint32_t sum)
{
	for (; size >= 4; p += 4, size -= 4)
		sum = mix(sum, get32(p));
	for (; size != 0; p++, size--)
		sum = mix(sum, *p);
	return sum;
}

static int32_t
benchmark(void)
{
	frame_t frames[FRAMES], answer;
	uint32_t count = 0, sum = 0;

	make_frames(frames);
	for (int n = 0; n < 10; n++) {
		for (int i = 0; i < FRAMES; i++) {
			outcome_t outcome = take_frame(&host_address,
			    &frames[i], count, &answer);

			if (outcome == ANSWER) {
				count++;
				sum = mix_bytes(answer.bytes, answer.size, sum);
			} else {
				sum = mix(sum, (uint32_t)outcome);
			}
		}
	}
	return (int32_t)mix(sum, count);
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
		fprintf(stderr, "usage: ethernet-udp [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
