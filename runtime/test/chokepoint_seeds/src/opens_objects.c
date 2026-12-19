/* A seed of the object access chokepoint: a source outside the object memory
 * and the interpreter that opens the object memory's own header, which
 * chokepoint_check.rb must refuse. */

#define SMLM_OBJECT_ACCESS

#include "object_access.h"
