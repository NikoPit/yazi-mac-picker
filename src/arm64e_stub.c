// No-op arm64e slice so Apple system processes (Dock, Finder, etc.)
// do not abort when DYLD_INSERT_LIBRARIES is set globally.
void __yazi_mac_picker_arm64e_stub(void) {}
