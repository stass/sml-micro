/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * feed: a list of posts of several kinds that is scrolled, of which only
 * those in the window have elements.
 *
 * Usage: feed [ITERATIONS]. Runs the benchmark ITERATIONS times (default 1),
 * prints the check value 252402718, or the first result that differs from it,
 * and exits 0 only when every run gave the check value. One iteration makes
 * the posts, opens the page and plays a session to it: the feed is scrolled
 * down and up again, and on the way posts are liked and unfolded and polls
 * voted in.
 */

#include <stdbool.h>
#include <stdint.h>

enum { CHECK = 252402718 };
enum { POSTS = 48, CHOICES = 3, SOURCE_SIZE = 16 };

/* How far around the window posts have elements. */
enum { WINDOW_HEIGHT = 400, MARGIN = 60 };

/* A note longer than this is folded. */
enum { FOLDED_SIZE = 40 };

/*
 * The posts have the numbers from FIRST_ID on; the numbers below are the keys
 * of the space over and under the window.
 */
enum { SPACE_OVER, SPACE_UNDER, FIRST_ID };

typedef struct note {
	int id;
	const char *text;
	bool is_unfolded;
} note_t;

typedef struct photo {
	char source[SOURCE_SIZE];
	const char *caption;
	int height;
} photo_t;

typedef struct poll {
	int id;
	const char *question;
	struct { const char *label; int votes; } choices[CHOICES];
	bool is_closed;
} poll_t;

typedef struct link {
	const char *title, *site;
} link_t;

/*
 * A post; revision counts its changes, so two posts of one id are equal if
 * their revisions are.
 */
typedef struct post {
	int id, revision;
	const char *author;
	int minutes, likes;
	bool is_liked;
	enum { NOTE, PHOTO, POLL, LINKED, SHARED } kind;
	union {
		note_t note;
		photo_t photo;
		poll_t poll;
		link_t link;
		struct { const char *remark; struct post *post; } shared;
	} body;
} post_t;

/*
 * The feed; top is the position of the window over it, and starts holds the
 * position of each post and of the end.
 */
typedef struct state {
	post_t *posts[POSTS];
	int starts[POSTS + 1];
	int top;
} state_t;

typedef struct event {
	enum { SCROLL, LIKE, UNFOLD, VOTE } kind;
	int distance;			/* SCROLL */
	int id;				/* the others */
	int choice;			/* VOTE */
	const char *text;
} event_t;

typedef struct part {
	enum {
		FEED, POST, AUTHOR, NOTE_BODY, PHOTO_BODY, POLL_BODY,
		LINK_BODY, ACTIONS
	} kind;
	union {
		const state_t *feed;
		struct {
			const post_t *post;
			int id, revision;
			bool is_nested;
		} post;
		struct { const char *name; int minutes; } author;
		note_t note;
		photo_t photo;
		poll_t poll;
		link_t link;
		struct { int id, likes; bool is_liked; } actions;
	} of;
} part_t;

#include "../components/components.h"

/* The height of a post on the screen. */
static int
height_of(const post_t *post)
{
	switch (post->kind) {
	case NOTE:
		return 56 + 16 * (post->body.note.is_unfolded ?
		    1 + (int)strlen(post->body.note.text) / FOLDED_SIZE : 1);
	case PHOTO:
		return 56 + post->body.photo.height + 16;
	case POLL:
		return 56 + 16 + 20 * CHOICES;
	case LINKED:
		return 56 + 32;
	case SHARED:
		return 56 + 16 + height_of(post->body.shared.post);
	}
	abort();
}

static void
set_starts(state_t *state)
{
	state->starts[0] = 0;
	for (int i = 0; i < POSTS; i++)
		state->starts[i + 1] = state->starts[i] +
		    height_of(state->posts[i]);
}

/* The first post that ends below position, by halves. */
static int
post_at(const state_t *state, int position)
{
	int low = 0, high = POSTS - 1;

	while (low < high) {
		int middle = (low + high) / 2;

		if (state->starts[middle + 1] > position)
			high = middle;
		else
			low = middle + 1;
	}
	return low;
}

static int
clamp(int n, int low, int high)
{
	return n < low ? low : n > high ? high : n;
}

static void
update(state_t *state, const event_t *event)
{
	post_t *post;

	if (event->kind == SCROLL) {
		state->top = clamp(state->top + event->distance, 0,
		    state->starts[POSTS] - WINDOW_HEIGHT);
		return;
	}
	post = state->posts[event->id - FIRST_ID];
	switch (event->kind) {
	case LIKE:
		post->likes += post->is_liked ? -1 : 1;
		post->is_liked = !post->is_liked;
		post->revision++;
		break;
	case UNFOLD:
		if (post->kind != NOTE)
			break;
		post->body.note.is_unfolded = !post->body.note.is_unfolded;
		post->revision++;
		break;
	case VOTE:
		if (post->kind != POLL || post->body.poll.is_closed)
			break;
		post->body.poll.choices[event->choice].votes++;
		post->body.poll.is_closed = true;
		post->revision++;
		break;
	case SCROLL:
		break;
	}
	set_starts(state);
}

static part_t
page(const state_t *state)
{
	return (part_t){ .kind = FEED, .of.feed = state };
}

static element_t *
space(int key, int height)
{
	return with_key(with_number(host(DIVISION, NULL), HEIGHT, height),
	    key);
}

static element_t *
post_part(const post_t *post, bool is_nested)
{
	return part_element((part_t){ .kind = POST,
	    .of.post = { post, post->id, post->revision, is_nested } });
}

static element_t *
render_feed(const state_t *state)
{
	int first = post_at(state, state->top - MARGIN);
	int last = post_at(state, state->top + WINDOW_HEIGHT + MARGIN);
	element_t *view = around(DIVISION, "feed",
	    space(SPACE_OVER, state->starts[first]));

	for (int i = first; i <= last; i++) {
		const post_t *post = state->posts[i];

		add(view, with_key(post_part(post, false), post->id));
	}
	return add(view, space(SPACE_UNDER,
	    state->starts[POSTS] - state->starts[last + 1]));
}

static element_t *
render_post(const post_t *post, bool is_nested)
{
	element_t *view = around(DIVISION, is_nested ? "nested post" : "post",
	    part_element((part_t){ .kind = AUTHOR,
	    .of.author = { post->author, post->minutes } }));

	switch (post->kind) {
	case NOTE:
		add(view, part_element((part_t){ .kind = NOTE_BODY,
		    .of.note = post->body.note }));
		break;
	case PHOTO:
		add(view, part_element((part_t){ .kind = PHOTO_BODY,
		    .of.photo = post->body.photo }));
		break;
	case POLL:
		add(view, part_element((part_t){ .kind = POLL_BODY,
		    .of.poll = post->body.poll }));
		break;
	case LINKED:
		add(view, part_element((part_t){ .kind = LINK_BODY,
		    .of.link = post->body.link }));
		break;
	case SHARED:
		add(view, around(PARAGRAPH, "remark",
		    text_element(post->body.shared.remark)));
		add(view, post_part(post->body.shared.post, true));
		break;
	}
	if (is_nested)
		return view;
	return add(view, part_element((part_t){ .kind = ACTIONS,
	    .of.actions = { post->id, post->likes, post->is_liked } }));
}

/* The time since a post was made. */
static element_t *
age(int minutes)
{
	char text[24];

	if (minutes < 60)
		snprintf(text, sizeof(text), "%d min", minutes);
	else
		snprintf(text, sizeof(text), "%d h", minutes / 60);
	return text_element(text);
}

static element_t *
render_note(const note_t *note)
{
	element_t *view = host(PARAGRAPH, "note");
	size_t size = strlen(note->text);
	element_t *fold;

	if (size <= FOLDED_SIZE)
		return add(view, text_element(note->text));
	fold = around(ANCHOR, "fold",
	    text_element(note->is_unfolded ? "less" : "more"));
	on(fold, CLICK, (event_t){ .kind = UNFOLD, .id = note->id });
	add(view, text_prefix_element(note->text,
	    note->is_unfolded ? size : FOLDED_SIZE));
	return add(view, fold);
}

static element_t *
render_poll(const poll_t *poll)
{
	element_t *list = host(LIST, NULL);
	int total = 0;

	for (int i = 0; i < CHOICES; i++)
		total += poll->choices[i].votes;
	for (int i = 0; i < CHOICES; i++) {
		element_t *label = text_element(poll->choices[i].label);
		char share[16];

		if (poll->is_closed) {
			snprintf(share, sizeof(share), "%d%%",
			    100 * poll->choices[i].votes / total);
			add(list, add(around(ITEM, "result", label),
			    around(SPAN, "share", text_element(share))));
		} else {
			add(list, around(ITEM, "choice",
			    on(around(BUTTON, NULL, label), CLICK,
			    (event_t){ .kind = VOTE, .id = poll->id,
			    .choice = i })));
		}
	}
	return add(around(DIVISION, "poll", around(PARAGRAPH, NULL,
	    text_element(poll->question))), list);
}

static element_t *
render(const part_t *part)
{
	element_t *view;

	switch (part->kind) {
	case FEED:
		return render_feed(part->of.feed);
	case POST:
		return render_post(part->of.post.post,
		    part->of.post.is_nested);
	case AUTHOR:
		view = around(HEADER, "author", around(STRONG, NULL,
		    text_element(part->of.author.name)));
		return add(view, around(SPAN, "age",
		    age(part->of.author.minutes)));
	case NOTE_BODY:
		return render_note(&part->of.note);
	case PHOTO_BODY:
		view = with_text(host(IMAGE, NULL), SOURCE,
		    part->of.photo.source);
		with_number(view, HEIGHT, part->of.photo.height);
		return add(around(DIVISION, "photo", view),
		    around(PARAGRAPH, "caption",
		    text_element(part->of.photo.caption)));
	case POLL_BODY:
		return render_poll(&part->of.poll);
	case LINK_BODY:
		view = around(ANCHOR, "link", around(STRONG, NULL,
		    text_element(part->of.link.title)));
		return add(view, around(SPAN, "site",
		    text_element(part->of.link.site)));
	case ACTIONS:
		view = around(BUTTON,
		    part->of.actions.is_liked ? "liked" : "like",
		    text_element("Like"));
		on(view, CLICK, (event_t){ .kind = LIKE,
		    .id = part->of.actions.id });
		return add(around(FOOTER, "actions", view),
		    around(SPAN, "likes",
		    number_element(part->of.actions.likes)));
	}
	abort();
}

static bool
same_poll(const poll_t *a, const poll_t *b)
{
	if (a->id != b->id || a->is_closed != b->is_closed ||
	    strcmp(a->question, b->question) != 0)
		return false;
	for (int i = 0; i < CHOICES; i++) {
		if (a->choices[i].votes != b->choices[i].votes ||
		    strcmp(a->choices[i].label, b->choices[i].label) != 0)
			return false;
	}
	return true;
}

static likeness_t
compare(const part_t *shown, const part_t *part)
{
	bool same = false;

	if (shown->kind != part->kind)
		return ANOTHER;
	switch (part->kind) {
	case FEED:
		break;
	case POST:
		same = shown->of.post.id == part->of.post.id &&
		    shown->of.post.revision == part->of.post.revision;
		break;
	case AUTHOR:
		same = shown->of.author.minutes == part->of.author.minutes &&
		    strcmp(shown->of.author.name, part->of.author.name) == 0;
		break;
	case NOTE_BODY:
		same = shown->of.note.id == part->of.note.id &&
		    shown->of.note.is_unfolded == part->of.note.is_unfolded &&
		    strcmp(shown->of.note.text, part->of.note.text) == 0;
		break;
	case PHOTO_BODY:
		same = shown->of.photo.height == part->of.photo.height &&
		    strcmp(shown->of.photo.source,
		    part->of.photo.source) == 0 &&
		    strcmp(shown->of.photo.caption,
		    part->of.photo.caption) == 0;
		break;
	case POLL_BODY:
		same = same_poll(&shown->of.poll, &part->of.poll);
		break;
	case LINK_BODY:
		same = strcmp(shown->of.link.title,
		    part->of.link.title) == 0 &&
		    strcmp(shown->of.link.site, part->of.link.site) == 0;
		break;
	case ACTIONS:
		same = shown->of.actions.id == part->of.actions.id &&
		    shown->of.actions.likes == part->of.actions.likes &&
		    shown->of.actions.is_liked == part->of.actions.is_liked;
		break;
	}
	return same ? SAME : CHANGED;
}

static const char *const authors[] = {
	"Ada", "Bruno", "Chandra", "Dmitri", "Elena"
};
static const char *const notes[] = {
	"The ferry runs again from Monday.",
	"We repaired the old mill over the weekend, and the wheel turns as it "
	"did a hundred years ago.",
	"Does anyone have a ladder to lend?",
	"Three things I learned from keeping bees: be slow, be calm, and never "
	"open the hive in the rain."
};

/* The post of number id, whose kind and content follow from the number. */
static post_t *
new_post(int id)
{
	post_t *post = allocate(sizeof(*post));
	int n = id - FIRST_ID;

	*post = (post_t){ .id = id, .author = authors[n % 5],
	    .minutes = 7 * n, .likes = n * n % 23 };
	switch (n % 6) {
	case 0:
	case 2:
		post->kind = NOTE;
		post->body.note = (note_t){ .id = id,
		    .text = notes[(n / 6 + n % 6 / 2) % 4] };
		break;
	case 1:
		post->kind = PHOTO;
		post->body.photo = (photo_t){ .caption = "Harbor at dawn",
		    .height = 80 + n % 3 * 30 };
		snprintf(post->body.photo.source, SOURCE_SIZE, "photo%d", n);
		break;
	case 3:
		post->kind = POLL;
		post->body.poll = (poll_t){ .id = id,
		    .question = "Where do we meet?", .choices = {
		    { "Library", n % 7 }, { "Harbor", n % 5 },
		    { "Market", n % 4 } } };
		break;
	case 4:
		post->kind = LINKED;
		post->body.link = (link_t){ "Tide tables", "harbor.example" };
		break;
	case 5:
		post->kind = SHARED;
		post->body.shared.remark = "Worth a look";
		post->body.shared.post = new_post(id - 4);
		break;
	}
	return post;
}

static void
free_post(post_t *post)
{
	if (post->kind == SHARED)
		free_post(post->body.shared.post);
	free(post);
}

/*
 * What the user does to the child of the feed at place: THE_LIKE has the place
 * of the actions within the post too, and THE_CHOICE the choice.
 */
#define	SCROLL_BY(distance)						\
	{ .depth = SENT, .event = { SCROLL, (distance) } }
#define	THE_LIKE(place, actions)					\
	{ .depth = 3, .path = { (place), (actions), 0 } }
#define	THE_FOLD(place)		{ .depth = 3, .path = { (place), 1, 1 } }
#define	THE_CHOICE(place, choice)					\
	{ .depth = 5, .path = { (place), 1, 1, (choice), 0 } }

static const step_t session[] = {
	THE_LIKE(1, 2), SCROLL_BY(80), THE_FOLD(3), SCROLL_BY(80),
	SCROLL_BY(80), SCROLL_BY(80), SCROLL_BY(80), THE_LIKE(3, 2),
	SCROLL_BY(80), SCROLL_BY(80), THE_LIKE(2, 3), SCROLL_BY(80),
	SCROLL_BY(80), THE_FOLD(2), SCROLL_BY(80), SCROLL_BY(80),
	THE_LIKE(3, 2), SCROLL_BY(80), SCROLL_BY(80), THE_LIKE(2, 2),
	SCROLL_BY(80), SCROLL_BY(80), THE_LIKE(3, 2), SCROLL_BY(80),
	SCROLL_BY(80), THE_LIKE(3, 3), SCROLL_BY(80), SCROLL_BY(80),
	THE_LIKE(2, 2), SCROLL_BY(80), SCROLL_BY(80), THE_LIKE(3, 2),
	SCROLL_BY(80), SCROLL_BY(80), THE_FOLD(2), SCROLL_BY(80),
	SCROLL_BY(80), THE_CHOICE(2, 0), SCROLL_BY(80), SCROLL_BY(80),
	THE_LIKE(3, 3), SCROLL_BY(80), SCROLL_BY(80), THE_FOLD(2),
	SCROLL_BY(80), SCROLL_BY(80), SCROLL_BY(80), SCROLL_BY(80),
	THE_LIKE(3, 2), SCROLL_BY(80), SCROLL_BY(80), THE_CHOICE(3, 0),
	SCROLL_BY(80), SCROLL_BY(2000), THE_LIKE(2, 2), SCROLL_BY(-160),
	SCROLL_BY(-160), SCROLL_BY(-160), THE_CHOICE(3, 0), SCROLL_BY(-160),
	SCROLL_BY(-160), THE_FOLD(2), SCROLL_BY(-160), SCROLL_BY(-160),
	THE_LIKE(2, 2), SCROLL_BY(-160), SCROLL_BY(-160), THE_FOLD(3),
	SCROLL_BY(-160), SCROLL_BY(-160), THE_LIKE(3, 2), SCROLL_BY(-160),
	SCROLL_BY(-160), THE_LIKE(3, 2), SCROLL_BY(-160), SCROLL_BY(-160),
	THE_FOLD(2), SCROLL_BY(-160), SCROLL_BY(-160), THE_LIKE(3, 3),
	SCROLL_BY(-160), SCROLL_BY(-9999), THE_LIKE(1, 2)
};

static int
benchmark(void)
{
	state_t state = { .top = 0 };
	int result;

	for (int i = 0; i < POSTS; i++)
		state.posts[i] = new_post(FIRST_ID + i);
	set_starts(&state);
	result = play(&state, session, sizeof(session) / sizeof(session[0]),
	    1);
	for (int i = 0; i < POSTS; i++)
		free_post(state.posts[i]);
	return result;
}

int
main(int argc, char *argv[])
{
	return run(argc, argv, benchmark, CHECK);
}
