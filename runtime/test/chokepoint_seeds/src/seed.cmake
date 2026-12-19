# A seed of the object access chokepoint: a build file that opens the object
# memory's own header to every source, which chokepoint_check.rb must refuse.

add_compile_options(-DSMLM_OBJECT_ACCESS)
