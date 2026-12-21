/*
 * Richards, ported from Octane's richards.js.
 *
 * Copyright 2006-2008 the V8 project authors. All rights reserved.
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are
 * met:
 *
 *     * Redistributions of source code must retain the above copyright
 *       notice, this list of conditions and the following disclaimer.
 *     * Redistributions in binary form must reproduce the above
 *       copyright notice, this list of conditions and the following
 *       disclaimer in the documentation and/or other materials provided
 *       with the distribution.
 *     * Neither the name of Google Inc. nor the names of its
 *       contributors may be used to endorse or promote products derived
 *       from this software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
 * "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
 * LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
 * A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
 * OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
 * SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
 * LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 * DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
 * THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 *
 * The Richards benchmark simulates the task dispatcher of an operating
 * system; Martin Richards wrote it in BCPL.
 *
 * Usage: richards [INNER_ITERATIONS]. Runs the benchmark INNER_ITERATIONS
 * times (default 1), the idle task scheduled IDLE_COUNT times in each run,
 * prints 23246, the number of packets queued, when every run queued 23246
 * packets and held a task 9297 times, or -1 when one did not, and exits 0
 * only in the first case.
 *
 * Each object of the original is allocated with malloc and freed at the
 * end of its run. A task is a struct whose first member is its run
 * function, the original's polymorphic method.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

enum {
	IDLE_COUNT = 10000,
	EXPECTED_QUEUE_COUNT = 23246,
	EXPECTED_HOLD_COUNT = 9297,
};

enum {
	ID_IDLE,
	ID_WORKER,
	ID_HANDLER_A,
	ID_HANDLER_B,
	ID_DEVICE_A,
	ID_DEVICE_B,
	NUMBER_OF_IDS,
};

enum { KIND_DEVICE, KIND_WORK };

enum { DATA_SIZE = 4 };

/* A task's state, a set of bits as in the original. */
enum {
	STATE_RUNNING = 0,
	STATE_RUNNABLE = 1,
	STATE_SUSPENDED = 2,
	STATE_HELD = 4,
	STATE_SUSPENDED_RUNNABLE = STATE_SUSPENDED | STATE_RUNNABLE,
};

#define STATE_NOT_HELD (~(unsigned)STATE_HELD)

/* A packet of work; packets also link into the work queues. */
typedef struct packet packet_t;
struct packet {
	packet_t	*link;
	int		 id;
	int		 kind;
	int		 a1;
	int		 a2[DATA_SIZE];
};

typedef struct scheduler scheduler_t;
typedef struct tcb tcb_t;
typedef struct task task_t;

/* A task: its run function and, in the struct that embeds it, the fields
   it keeps between runs. */
struct task {
	tcb_t	*(*run)(task_t *, scheduler_t *, packet_t *);
};

/* A task control block: a task, its queue of packets and its state. */
struct tcb {
	tcb_t		*link;
	int		 id;
	int		 priority;
	packet_t	*queue;
	task_t		*task;
	unsigned	 state;
};

/* The scheduler; current_tcb and current_id name the block running. */
struct scheduler {
	int	 queue_count;
	int	 hold_count;
	tcb_t	*blocks[NUMBER_OF_IDS];
	tcb_t	*list;
	tcb_t	*current_tcb;
	int	 current_id;
};

/* Each kind of task, its fields named as in the original. */
typedef struct {
	task_t		 task;
	unsigned	 v1;	/* the seed choosing the device to release */
	int		 count;	/* the runs left */
} idle_task_t;

typedef struct {
	task_t	 task;
	int	 v1;	/* the handler the next packet goes to */
	int	 v2;	/* the counter that fills a packet's data */
} worker_task_t;

typedef struct {
	task_t		 task;
	packet_t	*v1;	/* the queue of work packets */
	packet_t	*v2;	/* the queue of device packets */
} handler_task_t;

typedef struct {
	task_t		 task;
	packet_t	*v1;	/* the packet held until the next run */
} device_task_t;

static void *
allocate(size_t size)
{
	void *p = malloc(size);

	if (p == NULL)
		abort();
	return p;
}

/* The packets of one run, kept to be freed at its end: the eight a run
   creates. */
enum { PACKETS = 8 };
typedef struct {
	packet_t	*all[PACKETS];
	int		 n;
} packets_t;

static packet_t *
new_packet(packets_t *owned, packet_t *link, int id, int kind)
{
	packet_t *p = allocate(sizeof(*p));

	if (owned->n == PACKETS)
		abort();
	owned->all[owned->n++] = p;
	p->link = link;
	p->id = id;
	p->kind = kind;
	p->a1 = 0;
	for (int i = 0; i < DATA_SIZE; i++)
		p->a2[i] = 0;
	return p;
}

/* Adds packet to the end of the worklist queue and returns the worklist. */
static packet_t *
add_to(packet_t *packet, packet_t *queue)
{
	packet_t *next, *peek;

	packet->link = NULL;
	if (queue == NULL)
		return packet;
	next = queue;
	while ((peek = next->link) != NULL)
		next = peek;
	next->link = packet;
	return queue;
}

static bool
is_held_or_suspended(const tcb_t *t)
{
	return (t->state & STATE_HELD) != 0 || t->state == STATE_SUSPENDED;
}

/*
 * Adds packet to the queue of t and returns the block to run next: t when
 * the packet made it runnable and it outranks the running block task, else
 * task.
 */
static tcb_t *
check_priority_add(tcb_t *t, tcb_t *task, packet_t *packet)
{
	if (t->queue == NULL) {
		t->queue = packet;
		t->state |= STATE_RUNNABLE;
		if (t->priority > task->priority)
			return t;
	} else {
		t->queue = add_to(packet, t->queue);
	}
	return task;
}

/* Sends packet to the task its id names, as from the running task. */
static tcb_t *
queue_packet(scheduler_t *s, packet_t *packet)
{
	tcb_t *t = s->blocks[packet->id];

	if (t == NULL)
		return t;
	s->queue_count++;
	packet->link = NULL;
	packet->id = s->current_id;
	return check_priority_add(t, s->current_tcb, packet);
}

/* Releases the task id names and returns the block to run next. */
static tcb_t *
release(scheduler_t *s, int id)
{
	tcb_t *t = s->blocks[id];

	if (t == NULL)
		return t;
	t->state &= STATE_NOT_HELD;
	if (t->priority > s->current_tcb->priority)
		return t;
	return s->current_tcb;
}

/* Holds the running block until it is released and returns the next. */
static tcb_t *
hold_current(scheduler_t *s)
{
	s->hold_count++;
	s->current_tcb->state |= STATE_HELD;
	return s->current_tcb->link;
}

/* Suspends the running block until work is added to it. */
static tcb_t *
suspend_current(scheduler_t *s)
{
	s->current_tcb->state |= STATE_SUSPENDED;
	return s->current_tcb;
}

static tcb_t *
run_idle(task_t *task, scheduler_t *s, [[maybe_unused]] packet_t *packet)
{
	idle_task_t *idle = (idle_task_t *)task;

	idle->count--;
	if (idle->count == 0)
		return hold_current(s);
	if ((idle->v1 & 1) == 0) {
		idle->v1 = idle->v1 >> 1;
		return release(s, ID_DEVICE_A);
	}
	idle->v1 = (idle->v1 >> 1) ^ 0xD008;
	return release(s, ID_DEVICE_B);
}

static tcb_t *
run_device(task_t *task, scheduler_t *s, packet_t *packet)
{
	device_task_t *device = (device_task_t *)task;

	if (packet == NULL) {
		packet_t *v = device->v1;

		if (v == NULL)
			return suspend_current(s);
		device->v1 = NULL;
		return queue_packet(s, v);
	}
	device->v1 = packet;
	return hold_current(s);
}

static tcb_t *
run_worker(task_t *task, scheduler_t *s, packet_t *packet)
{
	worker_task_t *worker = (worker_task_t *)task;

	if (packet == NULL)
		return suspend_current(s);
	worker->v1 = worker->v1 == ID_HANDLER_A ? ID_HANDLER_B : ID_HANDLER_A;
	packet->id = worker->v1;
	packet->a1 = 0;
	for (int i = 0; i < DATA_SIZE; i++) {
		worker->v2++;
		if (worker->v2 > 26)
			worker->v2 = 1;
		packet->a2[i] = worker->v2;
	}
	return queue_packet(s, packet);
}

static tcb_t *
run_handler(task_t *task, scheduler_t *s, packet_t *packet)
{
	handler_task_t *handler = (handler_task_t *)task;

	if (packet != NULL) {
		if (packet->kind == KIND_WORK)
			handler->v1 = add_to(packet, handler->v1);
		else
			handler->v2 = add_to(packet, handler->v2);
	}
	if (handler->v1 != NULL) {
		int count = handler->v1->a1;
		packet_t *v;

		if (count < DATA_SIZE) {
			if (handler->v2 != NULL) {
				v = handler->v2;
				handler->v2 = handler->v2->link;
				v->a1 = handler->v1->a2[count];
				handler->v1->a1 = count + 1;
				return queue_packet(s, v);
			}
		} else {
			v = handler->v1;
			handler->v1 = handler->v1->link;
			return queue_packet(s, v);
		}
	}
	return suspend_current(s);
}

/* Runs the block t and returns the block to run next. */
static tcb_t *
run(scheduler_t *s, tcb_t *t)
{
	packet_t *packet;

	if (t->state == STATE_SUSPENDED_RUNNABLE) {
		packet = t->queue;
		t->queue = packet->link;
		t->state = t->queue == NULL ? STATE_RUNNING : STATE_RUNNABLE;
	} else {
		packet = NULL;
	}
	return t->task->run(t->task, s, packet);
}

static void
add_task(scheduler_t *s, int id, int priority, packet_t *queue, task_t *task)
{
	tcb_t *t = allocate(sizeof(*t));

	t->link = s->list;
	t->id = id;
	t->priority = priority;
	t->queue = queue;
	t->task = task;
	t->state = queue == NULL ? STATE_SUSPENDED : STATE_SUSPENDED_RUNNABLE;
	s->current_tcb = t;
	s->list = t;
	s->blocks[id] = t;
}

static void
add_running_task(scheduler_t *s, int id, int priority, packet_t *queue,
    task_t *task)
{
	add_task(s, id, priority, queue, task);
	s->current_tcb->state = STATE_RUNNING;
}

static task_t *
new_idle_task(unsigned v1, int count)
{
	idle_task_t *t = allocate(sizeof(*t));

	t->task.run = run_idle;
	t->v1 = v1;
	t->count = count;
	return &t->task;
}

static task_t *
new_worker_task(int v1, int v2)
{
	worker_task_t *t = allocate(sizeof(*t));

	t->task.run = run_worker;
	t->v1 = v1;
	t->v2 = v2;
	return &t->task;
}

static task_t *
new_handler_task(void)
{
	handler_task_t *t = allocate(sizeof(*t));

	t->task.run = run_handler;
	t->v1 = NULL;
	t->v2 = NULL;
	return &t->task;
}

static task_t *
new_device_task(void)
{
	device_task_t *t = allocate(sizeof(*t));

	t->task.run = run_device;
	t->v1 = NULL;
	return &t->task;
}

static void
schedule(scheduler_t *s)
{
	s->current_tcb = s->list;
	while (s->current_tcb != NULL) {
		if (is_held_or_suspended(s->current_tcb)) {
			s->current_tcb = s->current_tcb->link;
		} else {
			s->current_id = s->current_tcb->id;
			s->current_tcb = run(s, s->current_tcb);
		}
	}
}

/* One run of the benchmark: whether its counts are the expected ones. */
static bool
benchmark(void)
{
	scheduler_t *s = allocate(sizeof(*s));
	packets_t owned = { .n = 0 };
	packet_t *queue;
	bool verified;

	s->queue_count = 0;
	s->hold_count = 0;
	for (int i = 0; i < NUMBER_OF_IDS; i++)
		s->blocks[i] = NULL;
	s->list = NULL;
	s->current_tcb = NULL;
	s->current_id = 0;

	add_running_task(s, ID_IDLE, 0, NULL, new_idle_task(1, IDLE_COUNT));

	queue = new_packet(&owned, NULL, ID_WORKER, KIND_WORK);
	queue = new_packet(&owned, queue, ID_WORKER, KIND_WORK);
	add_task(s, ID_WORKER, 1000, queue, new_worker_task(ID_HANDLER_A, 0));

	queue = new_packet(&owned, NULL, ID_DEVICE_A, KIND_DEVICE);
	queue = new_packet(&owned, queue, ID_DEVICE_A, KIND_DEVICE);
	queue = new_packet(&owned, queue, ID_DEVICE_A, KIND_DEVICE);
	add_task(s, ID_HANDLER_A, 2000, queue, new_handler_task());

	queue = new_packet(&owned, NULL, ID_DEVICE_B, KIND_DEVICE);
	queue = new_packet(&owned, queue, ID_DEVICE_B, KIND_DEVICE);
	queue = new_packet(&owned, queue, ID_DEVICE_B, KIND_DEVICE);
	add_task(s, ID_HANDLER_B, 3000, queue, new_handler_task());

	add_task(s, ID_DEVICE_A, 4000, NULL, new_device_task());
	add_task(s, ID_DEVICE_B, 5000, NULL, new_device_task());

	schedule(s);

	verified = s->queue_count == EXPECTED_QUEUE_COUNT &&
	    s->hold_count == EXPECTED_HOLD_COUNT;
	while (s->list != NULL) {
		tcb_t *t = s->list;

		s->list = t->link;
		free(t->task);
		free(t);
	}
	for (int i = 0; i < owned.n; i++)
		free(owned.all[i]);
	free(s);
	return verified;
}

static int
inner_benchmark_loop(int n)
{
	for (; n > 0; n--) {
		if (!benchmark())
			return -1;
	}
	return EXPECTED_QUEUE_COUNT;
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
	if (end == argv[1] || *end != '\0' || errno != 0 || n < 1 ||
	    n > INT_MAX)
		return 0;
	return (int)n;
}

int
main(int argc, char *argv[])
{
	int n = count_argument(argc, argv);
	int result;

	if (n == 0) {
		fputs("usage: richards [ITERATIONS], a count from 1\n", stderr);
		return 2;
	}
	result = inner_benchmark_loop(n);

	printf("%d\n", result);
	return result == EXPECTED_QUEUE_COUNT ? 0 : 1;
}
