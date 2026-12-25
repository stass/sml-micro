# frozen_string_literal: true

# color_led_seeds.rb SOURCE OUT NAME
#
# Writes the driver of color LEDs with the fault NAME to OUT, for the test that
# must fail over it.  An edit whose text the driver no longer has once is refused.

SEEDS = {
  # A store of a pixel while the frame is on the wire.
  "set_through" => { "return (refuse(g, SMLM_KINDS_ERROR_ColorLed_strip_set_Busy));" => "(void)0;" },
  # A second frame while one is.
  "show_through" => { "return (refuse(g, SMLM_KINDS_ERROR_ColorLed_strip_show_Busy));" => "(void)0;" },
  # Two bytes of the order exchanged.
  "exchanged" => { "red << 24 | green << 16" => "green << 24 | red << 16" },
  # An index held to the kind's greatest length.
  "greatest_length" => { "index >= g->pixels" => "index >= 65535" },
  # An end under hold that leaves its frame to the next holder.
  "frame_kept" => {
    "settle(smlm_color_led_generator_t *g)\n{\n\tsmlm_color_led_off" =>
      "settle(smlm_color_led_generator_t *g)\n{\n\t" \
      "if (g->end == SMLM_KINDS_END_ColorLed_strip_off)\n\t\tsmlm_color_led_off"
  },
  # An end that sends no dark frame, whatever the policy.
  "end_skipped" => { "if (g->end == SMLM_KINDS_END_ColorLed_strip_off)\n\t\tsend" => "if (false)\n\t\tsend" },
  # A reset that looks for a frame before it leaves its mark.
  "looks_first" => {
    "atomic_store(&g->ending, 1);" =>
      "const uint32_t frame = atomic_load(&g->frame);\n\n\tatomic_store(&g->ending, 1);",
    "if (atomic_load(&g->frame) == PROGRAMS &&" => "if (frame == PROGRAMS &&"
  },
  # A signal only after a refused show.
  "set_untold" => {
    "return (refuse(g, SMLM_KINDS_ERROR_ColorLed_strip_set_Busy));" =>
      "return (SMLM_KINDS_ERROR_ColorLed_strip_set_Busy);"
  },
  # A signal after every frame.
  "always_told" => { "if (atomic_load(&g->refused) == 0)" => "if (false)" },
  # A refusal that does not look whether the frame ended before its note.
  "looks_once" => {
    "atomic_store(&g->refused, 1);\n\tif (atomic_load(&g->frame) == PROGRAMS)" =>
      "atomic_store(&g->refused, 1);\n\tif (false)"
  }
}.freeze

source, out, name = ARGV
text = File.read(source)
SEEDS.fetch(name).each do |from, to|
  raise "#{name}: the driver has #{text.scan(from).size} times: #{from}" unless text.scan(from).one?

  text = text.sub(from) { to }
end
File.write(out, text)
