/* Disable LeakSanitizer at build time (chsrc never frees by design); ASan + UBSan stay fully on. */
int __lsan_is_turned_off (void) { return 1; }
