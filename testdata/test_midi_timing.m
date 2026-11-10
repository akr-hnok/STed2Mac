/*  Does MIDISend honor timestamps when delivering to a virtual destination?  */
#import <CoreMIDI/CoreMIDI.h>
#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>

static MIDITimeStamp sT0;

static void ReadProc(const MIDIPacketList *pktlist, void *refCon, void *srcConnRefCon)
{
	MIDITimeStamp now = AudioGetCurrentHostTime();
	double ms = AudioConvertHostTimeToNanos(now - sT0) / 1.0e6;
	const MIDIPacket *p = &pktlist->packet[0];
	for (UInt32 i = 0; i < pktlist->numPackets; i++) {
		double sched = AudioConvertHostTimeToNanos(p->timeStamp - sT0) / 1.0e6;
		printf("received: %02x %02x %02x  arrival=%.1fms  scheduled=%.1fms\n",
		       p->data[0], p->data[1], p->data[2], ms, sched);
		fflush(stdout);
		p = MIDIPacketNext(p);
	}
}

int main(void)
{
	@autoreleasepool {
		MIDIClientRef client;
		MIDIEndpointRef dest;
		MIDIPortRef outPort;
		MIDIClientCreate(CFSTR("timing-test"), NULL, NULL, &client);
		MIDIDestinationCreate(client, CFSTR("timing-test-dest"), ReadProc, NULL, &dest);
		MIDIOutputPortCreate(client, CFSTR("timing-test-out"), &outPort);

		sT0 = AudioGetCurrentHostTime();
		MIDITimeStamp t1 = sT0;
		MIDITimeStamp t2 = sT0 + AudioConvertNanosToHostTime(500 * 1000000ULL);
		MIDITimeStamp t3 = sT0 + AudioConvertNanosToHostTime(1000 * 1000000ULL);

		unsigned char msg1[3] = {0x90, 60, 100};
		unsigned char msg2[3] = {0x90, 64, 100};
		unsigned char msg3[3] = {0x80, 60, 0};

		MIDIPacketList pl;
		MIDIPacket *pk;

		pk = MIDIPacketListInit(&pl);
		MIDIPacketListAdd(&pl, sizeof(pl), pk, t3, 3, msg3);
		MIDISend(outPort, dest, &pl);   /* send LATEST event FIRST */

		pk = MIDIPacketListInit(&pl);
		MIDIPacketListAdd(&pl, sizeof(pl), pk, t1, 3, msg1);
		MIDISend(outPort, dest, &pl);

		pk = MIDIPacketListInit(&pl);
		MIDIPacketListAdd(&pl, sizeof(pl), pk, t2, 3, msg2);
		MIDISend(outPort, dest, &pl);

		printf("sent. waiting 1.6s...\n");
		fflush(stdout);
		[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.6]];
		printf("done.\n");
	}
	return 0;
}
