#include "bcaps.h"
#include "bcaps_word.h"

void bcaps_boot(struct w2c_env* e) {
    w2c_machine_hwSetCaps(&e->machine, bcaps_declare(w2c_machine_hwCaps(&e->machine)));
}
