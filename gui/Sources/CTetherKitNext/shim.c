// SwiftPM builds a C target only if it has at least one source file. This target's real content is
// include/tetherkitnext_c.h (a symbolic link to the C++ side's header); the implementation lives in
// libtetherkitnext.dylib.
//
// Compiling the header here once also catches C++-only syntax in it at build time, before the Swift
// import fails on it.
#include "tetherkitnext_c.h"

// A non-exported dummy symbol, so linkers do not warn about an empty object file.
static const int tetherkitnext_c_shim_anchor = 0;
const int* tetherkitnext_c_shim_unused(void);
const int* tetherkitnext_c_shim_unused(void) { return &tetherkitnext_c_shim_anchor; }
