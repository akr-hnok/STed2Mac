/*  Headless test: can the STed2/sayleen engine parse an RCP file?  */
#include <stdio.h>
#include <stdlib.h>
#include "rcp_player.h"

int main(int argc, char **argv)
{
	FILE *fp;
	long size;
	unsigned char *buf;
	int rc, n = 0, total = 0;
	long step;
	unsigned char *ptr;
	int length, port;

	if (argc < 2) {
		fprintf(stderr, "usage: %s file.rcp\n", argv[0]);
		return 2;
	}
	fp = fopen(argv[1], "rb");
	if (!fp) {
		perror("fopen");
		return 2;
	}
	fseek(fp, 0, SEEK_END);
	size = ftell(fp);
	fseek(fp, 0, SEEK_SET);
	buf = (unsigned char *)malloc(size);
	if (fread(buf, 1, size, fp) != (size_t)size) {
		fprintf(stderr, "read error\n");
		return 2;
	}
	fclose(fp);
	printf("file: %s (%ld bytes)\n", argv[1], size);

	rc = rcpplayer_init(buf, size);
	printf("rcpplayer_init: %d\n", rc);
	if (rc != 0) {
		fprintf(stderr, "init failed\n");
		return 1;
	}

	while (rcpplayer_next_midi_event(&step, &ptr, &length, &port)) {
		if (n < 10) {
			int i;
			printf("step=%8ld port=%d len=%3d  ", step, port, length);
			for (i = 0; i < length && i < 8; i++)
				printf("%02x ", ptr[i]);
			printf("\n");
		}
		n++;
		total += length;
	}
	printf("parsed %d MIDI events (%d bytes of messages)\n", n, total);
	return n > 0 ? 0 : 1;
}
