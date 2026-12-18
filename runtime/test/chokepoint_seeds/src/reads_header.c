/* A seed of the container chokepoint: a source outside the reader that reads
 * a header field, which chokepoint_check.rb must refuse. */

#include "smlm_image.h"

unsigned
header_magic_at(void)
{
	return (SMLM_IMAGE_HEADER_MAGIC_OFFSET);
}
