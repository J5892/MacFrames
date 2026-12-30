// alias FILE: prints the old kind of alias to a file, which Finder wants for a window's background.
// (Swift can't see these functions any more.)
#include <CoreServices/CoreServices.h>
#include <stdio.h>
int main(int argc, char **argv) {
    FSRef file;
    AliasHandle alias = NULL;
    if (argc != 2 || FSPathMakeRef((const UInt8 *)argv[1], &file, NULL) != noErr || FSNewAlias(NULL, &file, &alias) != noErr || !alias) return 1;
    return fwrite(*alias, 1, GetAliasSize(alias), stdout) == (size_t)GetAliasSize(alias) ? 0 : 1;
}
