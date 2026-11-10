/*  RCP stream analysis: note on/off balance, message length anomalies  */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "rcp_player.h"

int main(int argc, char **argv)
{
	FILE *fp;
	long size;
	unsigned char *buf;
	long step;
	unsigned char *ptr;
	int length, port;
	/*  [port][ch][note] -> on count  */
	static int notes[4][16][128];
	int len_hist[8] = {0};
	int bad_status = 0;
	long last_step = 0;
	int events = 0;

	if (argc < 2) return 2;
	fp = fopen(argv[1], "rb");
	if (!fp) return 2;
	fseek(fp, 0, SEEK_END);
	size = ftell(fp);
	fseek(fp, 0, SEEK_SET);
	buf = (unsigned char *)malloc(size);
	if (fread(buf, 1, size, fp) != (size_t)size) return 2;
	fclose(fp);

	if (rcpplayer_init(buf, size) != 0) {
		fprintf(stderr, "init failed\n");
		return 1;
	}

	while (rcpplayer_next_midi_event(&step, &ptr, &length, &port)) {
		if (length == 0) continue;
		events++;
		last_step = step;
		if (length < 8) len_hist[length]++;
		else len_hist[7]++;
		if (ptr[0] < 0x80 && length > 0) {
			bad_status++;
			printf("RUNNING STATUS? step=%ld len=%d: %02x %02x %02x\n",
			       step, length, ptr[0], ptr[1], length > 2 ? ptr[2] : 0);
		}
		if (length >= 3 && (ptr[0] & 0xf0) == 0x90 && ptr[2] != 0)
			notes[port & 3][ptr[0] & 0x0f][ptr[1] & 0x7f]++;
		if (length >= 3 && ((ptr[0] & 0xf0) == 0x80 || ((ptr[0] & 0xf0) == 0x90 && ptr[2] == 0)))
			notes[port & 3][ptr[0] & 0x0f][ptr[1] & 0x7f]--;
	}
	printf("events=%d last_step=%ld\n", events, last_step);
	printf("length histogram: 1:%d 2:%d 3:%d 4+:%d\n",
	       len_hist[1], len_hist[2], len_hist[3], len_hist[7]);
	printf("messages without status byte: %d\n", bad_status);
	{
		int p, c, n, stuck = 0;
		for (p = 0; p < 4; p++)
			for (c = 0; c < 16; c++)
				for (n = 0; n < 128; n++)
					if (notes[p][c][n] > 0) {
						printf("UNBALANCED: port=%d ch=%d note=%d count=%d\n",
						       p, c, n, notes[p][c][n]);
						stuck += notes[p][c][n];
					}
		printf("stuck notes at end of stream: %d\n", stuck);
	}
	return 0;
}
