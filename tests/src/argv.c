/* Prints every argument in brackets and the current directory; exits with
 * the number given as the first argument if it is "exit=N". */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>

/* print a wide string as UTF-8 regardless of the console code page */
static void put_utf8(const char *pre, const wchar_t *w, const char *post)
{
    char buf[4096];
    int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, buf, sizeof(buf), NULL, NULL);
    fputs(pre, stdout);
    if (n > 0) fwrite(buf, 1, n - 1, stdout);
    fputs(post, stdout);
}

int wmain(int argc, wchar_t **argv)
{
    wchar_t cwd[MAX_PATH];
    int i, rc = 0;
    for (i = 1; i < argc; i++) {
        put_utf8("[", argv[i], "]\n");
        if (!wcsncmp(argv[i], L"exit=", 5)) rc = _wtoi(argv[i] + 5);
    }
    GetCurrentDirectoryW(MAX_PATH, cwd);
    put_utf8("cwd=", cwd, "\n");
    printf("ptr=%u\n", (unsigned)sizeof(void *) * 8);
    fflush(stdout);
    return rc;
}
