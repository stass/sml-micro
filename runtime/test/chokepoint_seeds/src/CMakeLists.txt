# A seed of the object access chokepoint: a build file that opens the
# interpreter's own header to a target, which chokepoint_check.rb must refuse.

target_compile_definitions(seed PRIVATE
    SMLM_INTERPRETER)
