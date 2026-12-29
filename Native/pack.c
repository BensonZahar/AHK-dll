/* Сжимает файл алгоритмом LZMS (Compression API Windows) для вшивания в ресурсы AHK.dll.
   pack.exe <вход> <выход>. Сразу распаковывает обратно и сверяет: битый ресурс в сборку не попадёт. */
#include <windows.h>
#include <compressapi.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define BLOCK (32u << 20)   /* один блок на всю UE4SS.dll — так сжимается лучше */

static int fail(const char *what)
{
    fprintf(stderr, "pack: %s (err %lu)\n", what, GetLastError());
    return 1;
}

int main(int argc, char **argv)
{
    FILE *f;
    long size;
    unsigned char *in, *out, *back;
    SIZE_T cap, packed = 0, got = 0;
    DWORD block = BLOCK;
    COMPRESSOR_HANDLE c;
    DECOMPRESSOR_HANDLE d;

    if (argc != 3) { fprintf(stderr, "usage: pack <in> <out>\n"); return 2; }
    f = fopen(argv[1], "rb");
    if (!f) return fail("cannot open input");
    fseek(f, 0, SEEK_END);
    size = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (size <= 0) return fail("input is empty");
    cap = (SIZE_T)size + (1u << 20);
    in = (unsigned char *)malloc(size);
    out = (unsigned char *)malloc(cap);
    back = (unsigned char *)malloc(size);
    if (!in || !out || !back) return fail("out of memory");
    if (fread(in, 1, size, f) != (size_t)size) return fail("read failed");
    fclose(f);

    if (!CreateCompressor(COMPRESS_ALGORITHM_LZMS, NULL, &c)) return fail("CreateCompressor");
    if (!SetCompressorInformation(c, COMPRESS_INFORMATION_CLASS_BLOCK_SIZE, &block, sizeof(block))) return fail("block size");
    if (!Compress(c, in, size, out, cap, &packed)) return fail("Compress");
    CloseCompressor(c);

    if (!CreateDecompressor(COMPRESS_ALGORITHM_LZMS, NULL, &d)) return fail("CreateDecompressor");
    if (!Decompress(d, out, packed, back, size, &got) || got != (SIZE_T)size || memcmp(in, back, size) != 0)
        return fail("round trip check failed");
    CloseDecompressor(d);

    f = fopen(argv[2], "wb");
    if (!f) return fail("cannot open output");
    if (fwrite(out, 1, packed, f) != packed || fclose(f) != 0) return fail("write failed");
    printf("pack: %ld -> %lu bytes\n", size, (unsigned long)packed);
    return 0;
}
