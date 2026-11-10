/*  SMF -> RCP (itor) -> stream balance analysis  */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "rcp_player.h"

extern int itor(unsigned char *smf_data, unsigned char *rcp_buf);
extern void itor_set_input_size(long size);

#define DATA_ADR_SIZE (1024*1024*4)

int main(int argc, char **argv)
{
	FILE *fp;
	long size;
	unsigned char *smfbuf, *rcpbuf;
	int rcpsize;
	long step;
	unsigned char *ptr;
	int length, port;
	static int notes[4][16][128];
	static int sustain[4][16]; /*  CC64 value per channel  */
	static int cc_seen[128];
	int events = 0, stuck = 0, p, c, n;

	if (argc < 2) return 2;
	fp = fopen(argv[1], "rb");
	if (!fp) { perror("fopen"); return 2; }
	fseek(fp, 0, SEEK_END);
	size = ftell(fp);
	fseek(fp, 0, SEEK_SET);
	smfbuf = (unsigned char *)malloc(size);
	if (fread(smfbuf, 1, size, fp) != (size_t)size) return 2;
	fclose(fp);

	rcpbuf = (unsigned char *)malloc(DATA_ADR_SIZE);
	itor_set_input_size(size);
	rcpsize = itor(smfbuf, rcpbuf);
	free(smfbuf);
	printf("%s: smf=%ld bytes -> rcp=%d bytes\n", argv[1], size, rcpsize);
	if (rcpsize <= 0) { free(rcpbuf); return 1; }

	if (rcpplayer_init(rcpbuf, rcpsize) != 0) {
		printf("  rcpplayer_init failed\n");
		free(rcpbuf);
		return 1;
	}
	while (rcpplayer_next_midi_event(&step, &ptr, &length, &port)) {
		if (length == 0) continue;
		events++;
		if (length >= 3 && (ptr[0] & 0xf0) == 0xb0) {
			cc_seen[ptr[1] & 0x7f] = 1;
			if (ptr[1] == 64)
				sustain[port & 3][ptr[0] & 0x0f] = ptr[2];
		}
		if (length >= 3 && (ptr[0] & 0xf0) == 0x90 && ptr[2] != 0)
			notes[port & 3][ptr[0] & 0x0f][ptr[1] & 0x7f]++;
		if (length >= 3 && ((ptr[0] & 0xf0) == 0x80 || ((ptr[0] & 0xf0) == 0x90 && ptr[2] == 0)))
			notes[port & 3][ptr[0] & 0x0f][ptr[1] & 0x7f]--;
	}
	for (p = 0; p < 4; p++)
		for (c = 0; c < 16; c++)
			for (n = 0; n < 128; n++)
				if (notes[p][c][n] > 0) {
					printf("  UNBALANCED: port=%d ch=%d note=%d count=%d\n", p, c, n, notes[p][c][n]);
					stuck += notes[p][c][n];
				}
	printf("  events=%d, stuck notes at end: %d\n", events, stuck);
	for (p = 0; p < 4; p++)
		for (c = 0; c < 16; c++)
			if (sustain[p][c] >= 64)
				printf("  SUSTAIN LEFT ON: port=%d ch=%d value=%d\n", p, c, sustain[p][c]);
	{
		int i, first = 1;
		printf("  CCs used:");
		for (i = 0; i < 128; i++)
			if (cc_seen[i]) { printf("%s%d", first ? " " : ",", i); first = 0; }
		printf("\n");
	}
	free(rcpbuf);
	return 0;
}
