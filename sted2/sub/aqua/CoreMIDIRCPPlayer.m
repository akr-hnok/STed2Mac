//
//  CoreMIDIRCPPlayer.m
//  STed2_aqua
//
//  Created by Toshi Nagata on Sun Jun 08 2003.
//  Copyright (c) 2003 Toshi Nagata. All rights reserved.
//

#import "rcp_player.h"
#import "CoreMIDIRCPPlayer.h"
/*  NOTE: a plain "rcddef.h" include resolves to sted2/itor/rcddef.h (a
    different, incompatible RCD_HEAD layout) via Xcode's headermap.
    Use a relative path to get the real one.  */
#include "../../rcddef.h"

#include <CoreMIDI/CoreMIDI.h>				/*  for MIDI input/output  */
#include <CoreAudio/CoreAudio.h>			/*  for timing functions  */
#include <AudioToolbox/AUGraph.h>			/*  for AUNode output  */
/*  AUMIDIController.h was removed from the modern SDK; use MIDIDestinationCreate instead  */
#include <AudioUnit/MusicDevice.h>
#include <unistd.h>
#include <stdatomic.h>

#define kMaxNumberOfPorts 2
#define kMaxPrefetchMicroseconds 1000000

#define kMaxMIDIMessageSize  256  /* Should match RCP_MAX_RESULT_SMF_SIZE in rcp.h */

#define GetHostTimeInMDTimeType()	((MDTimeType)(AudioConvertHostTimeToNanos(AudioGetCurrentHostTime()) / 1000))
#define ConvertMDTimeTypeToHostTime(tm)	AudioConvertNanosToHostTime((tm) * 1000)

void rcpplayer_engine(void);

static CoreMIDIRCPPlayer *sCurrentPlayer;
static MIDIClientRef	sMIDIClientRef = NULL;
static MIDIPortRef		sMIDIOutputPortRef = NULL;
static MIDIEndpointRef	sDest[kMaxNumberOfPorts];

static MIDISysexSendRequest sSysexRequest[kMaxNumberOfPorts];
static unsigned char sSysexSendBuffer[kMaxNumberOfPorts][kMaxMIDIMessageSize];

static char sStopPlaying;
static MIDITimeStamp sStartTimeStamp;
static MIDITimeStamp sLastTimeStamp;
static char sNoteOnTable[kMaxNumberOfPorts][16][128];

//  Next earliest timestamp for each port (to avoid too thick MIDI byte sequence)
static MIDITimeStamp sNextEarliestTimeForPort[kMaxNumberOfPorts];

//  Microsecond wait per MIDI byte (it depends on the hardware feature, so it should be 
//  assigned per port)
static int sWaitPerMIDIByte[kMaxNumberOfPorts];

//  Microsecond offset to avoid 'simultaneous event' in the different port
static int sOffsetMIDITime = 1;

#define DEBUG_RCP 0

#if DEBUG_RCP
#define sRCPDebugSize 200000
static long sRCPDebugCount;
static unsigned char *sRCPDebugBuffer;
#endif

@implementation CoreMIDIRCPPlayer

+ (CoreMIDIRCPPlayer *)currentPlayer
{
	if (sCurrentPlayer == nil)
		sCurrentPlayer = [[CoreMIDIRCPPlayer alloc] init];
	return sCurrentPlayer;
}

- (NSString *)deviceNameAtIndex: (int)index
{
	return nil;
}

- (void)setDevice: (NSString *)device forPort: (int)port
{
}

- (void)startPlaying:(id)argument
{
	playing = YES;
	sStopPlaying = 0;
	rcpplayer_engine();
	playing = NO;
	sStopPlaying = 0;
}

- (BOOL)isPlaying
{
	return playing;
}

@end

static AUGraph sGraph = NULL;
static AUNode sSynth, sSynth2;
static AUNode sMixer;
static AUNode sOutput;
static MusicDeviceComponent sMusicDev, sMusicDev2;
static MIDIEndpointRef sInternalSynthDest[2];

/* =================  MIDI input (for keyboard recording)  ================ */

#define kMIDIInputBufferSize  8192  /*  Must be a power of two  */

static MIDIPortRef sMIDIInputPortRef = NULL;
static unsigned char sMIDIInputBuffer[kMIDIInputBufferSize];
static _Atomic unsigned int sMIDIInputWriteIndex = 0;
static _Atomic unsigned int sMIDIInputReadIndex = 0;

/*  Sources already connected to our input port (MIDIPortConnectSource does
    NOT deduplicate: connecting the same source twice delivers every message
    twice, so we must track the connections ourselves)  */
#define kMaxConnectedSources 64
static MIDIEndpointRef sConnectedSources[kMaxConnectedSources];
static int sNumConnectedSources = 0;

static void
InputMIDIReadProc(const MIDIPacketList *pktlist, void *readProcRefCon, void *srcConnRefCon)
{
	/*  Called on CoreMIDI's delivery thread.
	    Single-producer/single-consumer ring buffer; drop on overflow  */
	MIDIPacket *packet = (MIDIPacket *)&pktlist->packet[0];
	UInt32 i, j;
	for (i = 0; i < pktlist->numPackets; i++) {
		for (j = 0; j < packet->length; j++) {
			unsigned int w = atomic_load_explicit(&sMIDIInputWriteIndex, memory_order_relaxed);
			unsigned int next = (w + 1) & (kMIDIInputBufferSize - 1);
			if (next == atomic_load_explicit(&sMIDIInputReadIndex, memory_order_acquire))
				return;  /*  Buffer full: drop the rest  */
			sMIDIInputBuffer[w] = packet->data[j];
			atomic_store_explicit(&sMIDIInputWriteIndex, next, memory_order_release);
		}
		packet = MIDIPacketNext(packet);
	}
}

void
coremidi_input_rescan(void)
{
	/*  (Re-)connect the input port to every MIDI source in the system  */
	ItemCount i, n;
	int j, k;
	if (sMIDIInputPortRef == NULL)
		return;
	n = MIDIGetNumberOfSources();

	/*  Connect newly appeared sources  */
	for (i = 0; i < n; i++) {
		MIDIEndpointRef src = MIDIGetSource(i);
		int found = 0;
		if (src == NULL)
			continue;
		for (j = 0; j < sNumConnectedSources; j++) {
			if (sConnectedSources[j] == src) {
				found = 1;
				break;
			}
		}
		if (!found && sNumConnectedSources < kMaxConnectedSources) {
			if (MIDIPortConnectSource(sMIDIInputPortRef, src, NULL) == noErr)
				sConnectedSources[sNumConnectedSources++] = src;
		}
	}

	/*  Disconnect sources that have disappeared  */
	for (j = 0; j < sNumConnectedSources; ) {
		int stillThere = 0;
		for (i = 0; i < n; i++) {
			if (MIDIGetSource(i) == sConnectedSources[j]) {
				stillThere = 1;
				break;
			}
		}
		if (stillThere) {
			j++;
		} else {
			MIDIPortDisconnectSource(sMIDIInputPortRef, sConnectedSources[j]);
			for (k = j + 1; k < sNumConnectedSources; k++)
				sConnectedSources[k - 1] = sConnectedSources[k];
			sNumConnectedSources--;
		}
	}
}

static void
MIDISetupChangeNotifyProc(const MIDINotification *message, void *refCon)
{
	/*  Re-scan sources when devices are added or removed  */
	coremidi_input_rescan();
}

void
coremidi_input_init(void)
{
	CoreMIDIInitIfNeeded();
	if (sMIDIInputPortRef == NULL) {
		if (MIDIInputPortCreate(sMIDIClientRef, CFSTR("STed2 input port"),
								InputMIDIReadProc, NULL, &sMIDIInputPortRef) != noErr) {
			sMIDIInputPortRef = NULL;
			return;
		}
		coremidi_input_rescan();
	}
}

int
coremidi_input_available(void)
{
	unsigned int w, r;
	if (sMIDIInputPortRef == NULL)
		return 0;
	w = atomic_load_explicit(&sMIDIInputWriteIndex, memory_order_acquire);
	r = atomic_load_explicit(&sMIDIInputReadIndex, memory_order_relaxed);
	return (w != r) ? 1 : 0;
}

int
coremidi_input_source_count(void)
{
	/*  Number of MIDI sources currently connected to our input port  */
	return sNumConnectedSources;
}

int
coremidi_input_get_byte(void)
{
	unsigned int r, w;
	int byte;
	coremidi_input_init();
	if (sMIDIInputPortRef == NULL)
		return -1;
	r = atomic_load_explicit(&sMIDIInputReadIndex, memory_order_relaxed);
	w = atomic_load_explicit(&sMIDIInputWriteIndex, memory_order_acquire);
	if (r == w)
		return -1;
	byte = sMIDIInputBuffer[r];
	atomic_store_explicit(&sMIDIInputReadIndex, (r + 1) & (kMIDIInputBufferSize - 1), memory_order_release);
	return byte;
}

/*  MIDI read proc: forward incoming MIDI messages to the DLS synth AudioUnit  */
static void
InternalSynthMIDIReadProc(const MIDIPacketList *pktlist, void *readProcRefCon, void *srcConnRefCon)
{
	MusicDeviceComponent dev = *(MusicDeviceComponent *)readProcRefCon;
	MIDIPacket *packet = (MIDIPacket *)&pktlist->packet[0];
	UInt32 i, j;
	for (i = 0; i < pktlist->numPackets; i++) {
		UInt32 len = packet->length;
		if (len > 0) {
			if (packet->data[0] == 0xf0) {
				/*  SysEx  */
				MusicDeviceSysEx(dev, packet->data, len);
			} else {
				/*  Channel voice / system common messages (up to 3 bytes)  */
				UInt32 n = (len > 3 ? 3 : len);
				UInt8 msg[3] = {0, 0, 0};
				for (j = 0; j < n; j++)
					msg[j] = packet->data[j];
				MusicDeviceMIDIEvent(dev, msg[0], msg[1], msg[2], 0);
			}
		}
		packet = MIDIPacketNext(packet);
	}
}

static void
InitInternalSynth(void)
{
	OSStatus sts;
	ComponentDescription desc;
	UInt32 unum;
//	int ch;

	sts = NewAUGraph(&sGraph);

	desc.componentType = kAudioUnitType_MusicDevice;
	desc.componentSubType = kAudioUnitSubType_DLSSynth;
	desc.componentManufacturer = kAudioUnitManufacturer_Apple;
	desc.componentFlags = desc.componentFlagsMask = 0;
//	sts = AUGraphNewNode(sGraph, &desc, 0, NULL, &sSynth);
//	sts = AUGraphNewNode(sGraph, &desc, 0, NULL, &sSynth2);
	sts = AUGraphAddNode(sGraph, &desc, &sSynth);
	sts = AUGraphAddNode(sGraph, &desc, &sSynth2);

	/*  Mixer  */
	desc.componentType = kAudioUnitType_Mixer;
	desc.componentSubType = kAudioUnitSubType_StereoMixer;
//	desc.componentManufacturer = kAudioUnitID_StereoMixer;
	sts = AUGraphAddNode(sGraph, &desc, &sMixer);

	/*  Default output  */
	desc.componentType = kAudioUnitType_Output;
	desc.componentSubType = kAudioUnitSubType_DefaultOutput;
//	desc.componentManufacturer = kAudioUnitID_DefaultOutput;
	sts = AUGraphAddNode(sGraph, &desc, &sOutput);

	sts = AUGraphConnectNodeInput(sGraph, sSynth, 0, sMixer, 0);
	sts = AUGraphConnectNodeInput(sGraph, sSynth2, 0, sMixer, 1);
	
	sts = AUGraphConnectNodeInput(sGraph, sMixer, 0, sOutput, 0);
	
	sts = AUGraphGetNodeCount(sGraph, &unum);
	
	sts = AUGraphOpen(sGraph);
	
	sts = AUGraphNodeInfo(sGraph, sSynth, NULL, &sMusicDev);
	sts = AUGraphNodeInfo(sGraph, sSynth2, NULL, &sMusicDev2);
	
	/*  Create virtual MIDI endpoints and route the input to the DLS synth  */
	sts = MIDIDestinationCreate(sMIDIClientRef, CFSTR("Internal Synth"), InternalSynthMIDIReadProc, &sMusicDev, &sInternalSynthDest[0]);
	sts = MIDIDestinationCreate(sMIDIClientRef, CFSTR("Internal Synth 2"), InternalSynthMIDIReadProc, &sMusicDev2, &sInternalSynthDest[1]);
	
	sts = AUGraphInitialize(sGraph);
	sts = AUGraphStart(sGraph);
	
#if 0
	for (ch = 0; ch < 16; ch++) {
		/*  Reset all controllers  */
		sts = MusicDeviceMIDIEvent(sMusicDev, 0xb0 + ch, 0x79, 0, 0);
		sts = MusicDeviceMIDIEvent(sMusicDev, 0xb0 + ch, 7, 127, 0);
		sts = MusicDeviceMIDIEvent(sMusicDev, 0xc0 + ch, 0, 0, 0);
	//	sts = MusicDeviceMIDIEvent(gMusicDev, 0x90 + ch, 60 + ch, 127, 0);
	}
//	sts = MusicDeviceMIDIEvent(gMusicDev, 0xC0, 0, 0, 0);
//	sts = MusicDeviceMIDIEvent(gMusicDev, 0xB0, 7, 127, 0);
//	sts = MusicDeviceMIDIEvent(gMusicDev, 0x90, 60, 127, 0);
#endif	
}

void
CoreMIDIInitIfNeeded(void)
{
	int i;
	if (sMIDIClientRef == NULL) {
		MIDIClientCreate(CFSTR("STed2 Mac"), MIDISetupChangeNotifyProc, NULL, &sMIDIClientRef);
		if (sMIDIOutputPortRef == NULL)
			MIDIOutputPortCreate(sMIDIClientRef, CFSTR("STed2 output port"), &sMIDIOutputPortRef);
		if (sGraph == NULL)
			InitInternalSynth();
		for (i = 0; i < sizeof(sDest) / sizeof(sDest[0]); i++)
			sDest[i] = NULL;
	}
	for (i = 0; i < kMaxNumberOfPorts; i++)
		sWaitPerMIDIByte[i] = 300;
	sOffsetMIDITime = 1;
}

NSString *
CoreMIDIDeviceNameAtIndex(int index)
{
	MIDIEndpointRef eref;
	CFStringRef name, name2;
	NSString *string;
	SInt32 i;
	MIDIObjectType objType;
	MIDIObjectRef oref;
	MIDIEntityRef enref;
	MIDIDeviceRef dref;
	CoreMIDIInitIfNeeded();
	eref = MIDIGetDestination(index);
	if (eref == NULL)
		return nil;
	name = name2 = NULL;
	if (MIDIObjectGetIntegerProperty(eref, kMIDIPropertyConnectionUniqueID, &i) == noErr
	&& i != 0
	&& MIDIObjectFindByUniqueID(i, &oref, &objType) == noErr) {
		MIDIObjectGetStringProperty(oref, kMIDIPropertyName, &name);
	} else {
		MIDIObjectGetStringProperty(eref, kMIDIPropertyName, &name);
		if (MIDIEndpointGetEntity(eref, &enref) == noErr
			&& enref != NULL
			&& MIDIEntityGetDevice(enref, &dref) == noErr
			&& dref != NULL) {
			if (MIDIObjectGetStringProperty(dref, kMIDIPropertyName, &name2) != noErr)
				name2 = NULL;
		}
	}
	if (name2 != NULL && [(NSString *)name2 isEqualToString:(NSString *)name]) {
		//  Some MIDI device has the same name for entity and port (like NSX-39)
		CFRelease(name2);
		name2 = NULL;
	}
	string = [NSString stringWithString:(NSString *)name];
	CFRelease(name);
	if (name2 != NULL) {
		string = [NSString stringWithFormat:@"%@-%@", (NSString *)name2, string];
		CFRelease(name2);
	}
	return string;
}

void
CoreMIDISelectDeviceForPort(int index, int port)
{
	CoreMIDIInitIfNeeded();
	sDest[port % kMaxNumberOfPorts] = MIDIGetDestination(index);
}

void
CoreMIDISelectDeviceByNameForPort(const char *name, int port)
{
	int n;
	NSString *str;
	CoreMIDIInitIfNeeded();
	n = 0;
	while ((str = CoreMIDIDeviceNameAtIndex(n)) != nil) {
		if (strcasecmp(name, [str UTF8String]) == 0) {
			CoreMIDISelectDeviceForPort(n, port);
			return;
		}
		n++;
	}
}

OSStatus
CoreMIDISend(unsigned char *ptr, int length, int port, MIDITimeStamp atTime)
{
	MIDIPacketList	packetList;
	MIDIPacket *	packetPtr;
	OSStatus sts;
	port = port % kMaxNumberOfPorts;
	if (length <= 0 || sDest[port] == NULL)
		return 0;
	if (ptr[0] == 0xf0) {
		/*  Sysex  */
		MIDISysexSendRequest *rp = &sSysexRequest[port];
		while (rp->bytesToSend > 0)
			usleep(10000);  /*  Wait until the last sysex sent to the same port has completed */
		if (length > kMaxMIDIMessageSize)
			length = kMaxMIDIMessageSize;
		memmove(sSysexSendBuffer[port], ptr, length);
		rp->destination = sDest[port];
		rp->data = sSysexSendBuffer[port];
		rp->bytesToSend = length;
		rp->complete = 0;
		rp->completionProc = NULL;
		rp->completionRefCon = NULL;
		sts = MIDISendSysex(rp);
	} else {
		unsigned char b;
		packetPtr = MIDIPacketListInit(&packetList);
		packetPtr = MIDIPacketListAdd(&packetList, sizeof(packetList), packetPtr, atTime, length, ptr);
		sts = MIDISend(sMIDIOutputPortRef, sDest[port], &packetList);
		b = ptr[0] & 0xf0;
		if (b == 0x80 || b == 0x90) {
			char *pp = &sNoteOnTable[port][ptr[0] & 0x0f][ptr[1]];
			if (b == 0x80 || ptr[2] == 0) {
				/*  Note off  */
				(*pp)--;
			} else {
				/*  Note on  */
				(*pp)++;
			}
		}
	}
	return sts;
}

void
CoreMIDIAllSoundOff(void)
{
	int port, ch;
	
	/*  Flush all output that are scheduled for future delivery  */
	MIDIFlushOutput(NULL);
	/*  All sound off  */
	for (port = 0; port < 2; port++) {
		for (ch = 0; ch < 16; ch++) {
			unsigned char buf[4];
			/*  All sound off  */
			buf[0] = 0xb0 + ch;
			buf[1] = 0x78;
			buf[2] = 0;
			CoreMIDISend(buf, 3, port, 0);
		}
	}
}

#if DEBUG_RCP
static void
dump_debug_rcp(void)
{
	FILE *fp = fopen("sted2_debug_rcp.log", "w");
	int n = 0;
	int m;
	unsigned char *p;
	static unsigned char tbl[16][128];
	unsigned char *pp;
	memset(tbl, 0, sizeof(tbl));
	while (n < sRCPDebugCount) {
		UInt32 t1, t2;
		unsigned char c;
		p = sRCPDebugBuffer + n;
		t1 = p[0] + ((UInt32)p[1] << 8) + ((UInt32)p[2] << 16) + ((UInt32)p[3] << 24);
		t2 = p[4] + ((UInt32)p[5] << 8) + ((UInt32)p[6] << 16) + ((UInt32)p[7] << 24);
		fprintf(fp, "%-10d %-10d", (int)t1, (int)t2);
		m = p[8];
		c = p[9];
		if ((c & 0xf0) == 0x80 || ((c & 0xf0) == 0x90 && p[11] == 0)) {
			pp = &tbl[c & 0x0f][p[10] & 0x7f];
			(*pp)--;
			fprintf(fp, "%2d OFF %3d   0 [%d]\n", c & 0x0f, p[10], *pp);
		} else if ((c & 0xf0) == 0x90) {
			pp = &tbl[c & 0x0f][p[10] & 0x7f];
			(*pp)++;
			fprintf(fp, "%2d ON  %3d %3d [%d]\n", c & 0x0f, p[10], p[11], *pp);
		} else {
			int i;
			for (i = 0; i < m && i < 8; i++) {
				fprintf(fp, "%02x ", p[9 + i]);
			}
			fprintf(fp, "\n");
		}
		n += 9 + m;
	}
	for (n = 0; n < 16; n++) {
		for (m = 0; m < 128; m++) {
			if (tbl[n][m] != 0) {
				fprintf(fp, "%d:%d(%d) ", n, m, tbl[n][m]);
			}
		}
	}
	fprintf(fp, "\n");
	fclose(fp);
}

#endif

#define ConvertMicrosToHostTime(t) (AudioConvertNanosToHostTime((t) * 1000))

extern struct RCD_HEAD *rcd;

/*  Recording support: free-running RCD clock (see header)  */
static int sFreeRun = 0;
static int sFreeRunTimebase = 0;

void
set_coremidi_rcpplayer_freerun(int on, int timebase)
{
	sFreeRun = on;
	sFreeRunTimebase = timebase;
}

/*  Drive the RCD status fields from the host clock, like the X68000
    RCD daemon did: rcd->stepcount advances with the tempo map, and
    rcd->panel_tempo mirrors the current tempo for the record screen  */
static void
update_rcd_clock(void)
{
	double elapsed_us;
	long curstep, tempo_us;
	int tb;
	if (rcd == NULL)
		return;
	elapsed_us = AudioConvertHostTimeToNanos(AudioGetCurrentHostTime() - sStartTimeStamp) / 1000.0;
	tb = rcpplayer_timebase();
	if (tb <= 0)
		tb = sFreeRunTimebase;
	curstep = rcpplayer_step_at_microseconds(elapsed_us, tb);
	if (curstep < 0)
		curstep = 0;
	rcd->stepcount = (int)curstep;
	tempo_us = rcpplayer_current_tempo_us();
	if (tempo_us <= 0)
		tempo_us = 500000;
	rcd->panel_tempo = (int)(60000000L / tempo_us);
	/*  Mark every track position dirty with negative values, like the
	    X68000 RCD daemon's continuous position writes. Consumers call
	    STed_MeasureConversion(), which only converts when bar/step is
	    negative, to obtain the current measure/step display values  */
	{
		int tr;
		for (tr = 0; tr < TRK_NUM; tr++) {
			rcd->bar[tr] = -1;
			rcd->step[tr] = -1;
		}
	}
}

/*  Player engine; to be called after rcpplayer_init() in a separate thread  */
void
rcpplayer_engine(void)
{
	MIDITimeStamp currentTime, nextTime, nextEventTime, offsetTime, prefetchTime;
	long step;
	unsigned char *ptr;
	int length, port;
	OSStatus sts;
	MIDITimeStamp waitPerMIDIByte[kMaxNumberOfPorts];

	sStartTimeStamp = AudioGetCurrentHostTime();
	currentTime = sStartTimeStamp;

	for (port = 0; port < kMaxNumberOfPorts; port++) {
		waitPerMIDIByte[port] = ConvertMicrosToHostTime(sWaitPerMIDIByte[port]);
		sNextEarliestTimeForPort[port] = sStartTimeStamp;
	}

	prefetchTime = ConvertMicrosToHostTime(kMaxPrefetchMicroseconds);
	offsetTime = ConvertMicrosToHostTime(sOffsetMIDITime);

	while (rcpplayer_next_midi_event(&step, &ptr, &length, &port)) {
		if (length == 0 || ptr[0] == 0xff)
			continue;
		nextEventTime = sStartTimeStamp + ConvertMicrosToHostTime(rcpplayer_step_to_microseconds(step));
		while (nextEventTime > currentTime + prefetchTime) {
			MIDITimeStamp napTime = nextEventTime - currentTime - prefetchTime;
			/*  In free-run (recording) mode, wake up periodically to drive
			    the RCD clock even during long gaps without events  */
			if (sFreeRun && napTime > ConvertMicrosToHostTime(50000))
				napTime = ConvertMicrosToHostTime(50000);
			usleep(AudioConvertHostTimeToNanos(napTime) / 1000);
			currentTime = AudioGetCurrentHostTime();
			if (sFreeRun)
				update_rcd_clock();
			if (sStopPlaying)
				break;
		}
	//	printf("step %ld, nextTime %qd, port %d, length %d, %02x %02x %02x\n",
	//		step, nextTime, port, length, (int)ptr[0], (int)ptr[1], (int)ptr[2]);
		
		nextTime = nextEventTime;
		if (nextTime < sNextEarliestTimeForPort[port])
			nextTime = sNextEarliestTimeForPort[port];
		if (nextTime < sLastTimeStamp + offsetTime)
			nextTime = sLastTimeStamp + offsetTime;
		sLastTimeStamp = nextTime;
		sts = CoreMIDISend(ptr, length, port, nextTime);
		sNextEarliestTimeForPort[port] = nextTime + waitPerMIDIByte[port] * length;

#if DEBUG_RCP
		{
			UInt32 lastMicro = AudioConvertHostTimeToNanos(sLastTimeStamp - sStartTimeStamp) / 1000;
			UInt32 nextMicro = AudioConvertHostTimeToNanos(nextEventTime - sStartTimeStamp) / 1000;
			nextMicro = sts;
			int n = (length >= 256 ? 255 : length);
			if (sRCPDebugCount + 9 + n < sRCPDebugSize) {
				unsigned char *pp = sRCPDebugBuffer + sRCPDebugCount;
				*pp++ = lastMicro & 0xff;
				*pp++ = (lastMicro >> 8) & 0xff;
				*pp++ = (lastMicro >> 16) & 0xff;
				*pp++ = (lastMicro >> 24) & 0xff;
				*pp++ = nextMicro & 0xff;
				*pp++ = (nextMicro >> 8) & 0xff;
				*pp++ = (nextMicro >> 16) & 0xff;
				*pp++ = (nextMicro >> 24) & 0xff;
				*pp++ = n;
				memmove(pp, ptr, n);
				sRCPDebugCount += 9 + n;
			}
		}
#endif
		update_rcd_clock();
		if (sStopPlaying)
			break;
	}

	/*  Free-run (recording) mode: keep the RCD clock running even after
	    all song events have been sent, until stop is requested  */
	while (sFreeRun && !sStopPlaying) {
		usleep(2000);
		update_rcd_clock();
	}
}

void
stop_coremidi_rcpplayer(void)
{
	int port, ch, i, j;
	CoreMIDIRCPPlayer *player = [CoreMIDIRCPPlayer currentPlayer];
	if ([player isPlaying]) {
		sStopPlaying = 1;
		while ([player isPlaying])
			usleep(100000);
	}
	/*  Discard all pending (prefetched) events that are still scheduled for
	    future delivery. Otherwise queued note-ons would be delivered AFTER the
	    note-offs sent below, leaving those notes hanging forever.  */
	MIDIFlushOutput(NULL);
	/*  Send Note-off (timestamp 0 = send immediately)  */
	for (port = 0; port < 2; port++) {
		for (ch = 0; ch < 16; ch++) {
			for (i = 0; i < 128; i++) {
				for (j = sNoteOnTable[port][ch][i]; j > 0; j--) {
					unsigned char buf[4];
					buf[0] = 0x80 + ch;
					buf[1] = i;
					buf[2] = 0;
					CoreMIDISend(buf, 3, port, 0);
				}
				sNoteOnTable[port][ch][i] = 0;
			}
		}
	}
	
#if DEBUG_RCP
	dump_debug_rcp();
#endif
	
}

void
play_coremidi_rcpplayer(char *rcp_data_ptr, int data_length)
{
	CoreMIDIRCPPlayer *player;
	rcpplayer_init((unsigned char *)rcp_data_ptr, data_length);
#if DEBUG_RCP
	sRCPDebugBuffer = (unsigned char *)realloc(sRCPDebugBuffer, sRCPDebugSize);
	sRCPDebugCount = 0;
#endif
	player = [CoreMIDIRCPPlayer currentPlayer];
	if ([player isPlaying]) {
		stop_coremidi_rcpplayer();
	}
	sLastTimeStamp = 0;
	[NSThread detachNewThreadSelector:@selector(startPlaying:) toTarget:player withObject:nil];
}

int
is_coremidi_playing(void)
{
	if ([[CoreMIDIRCPPlayer currentPlayer] isPlaying])
		return 1;
	else return 0;
}

void
exit_coremidi_rcpplayer(void)
{
	/* Do nothing */
}

/* ============  MIDI thru: route md_put bytes to the port A destination  ============ */

static unsigned char sThruMessage[3];
static int sThruBytesNeeded = 0;
static int sThruBytesReceived = 0;
static unsigned char sThruRunningStatus = 0;
static unsigned char sThruSysexBuffer[kMaxMIDIMessageSize];
static int sThruSysexLength = 0;
static int sThruInSysex = 0;

static void
ThruDispatchMessage(void)
{
	if (sThruBytesReceived == 0)
		return;
	/*  Echo to the destination selected for port A (e.g. an external
	    synth), like the X68000's single MIDI OUT. Fall back to the
	    internal DLS synth when no destination is configured  */
	if (sDest[0] != NULL) {
		CoreMIDISend(sThruMessage, sThruBytesReceived, 0, 0);
	} else if (sMusicDev != NULL) {
		MusicDeviceMIDIEvent(sMusicDev, sThruMessage[0],
							 sThruBytesReceived > 1 ? sThruMessage[1] : 0,
							 sThruBytesReceived > 2 ? sThruMessage[2] : 0, 0);
	}
}

void
coremidi_synth_put_byte(char c)
{
	unsigned char b = (unsigned char)c;
	CoreMIDIInitIfNeeded();

	/*  System realtime messages may appear anywhere; the synth ignores them  */
	if (b >= 0xf8)
		return;

	if (sThruInSysex) {
		if (b == 0xf7) {
			if (sThruSysexLength < kMaxMIDIMessageSize)
				sThruSysexBuffer[sThruSysexLength++] = b;
			if (sThruSysexLength > 0) {
				if (sDest[0] != NULL)
					CoreMIDISend(sThruSysexBuffer, sThruSysexLength, 0, 0);
				else if (sMusicDev != NULL)
					MusicDeviceSysEx(sMusicDev, sThruSysexBuffer, sThruSysexLength);
			}
			sThruInSysex = 0;
			sThruSysexLength = 0;
		} else if (b >= 0x80) {
			sThruInSysex = 0;  /*  Aborted sysex  */
			sThruSysexLength = 0;
		} else if (sThruSysexLength < kMaxMIDIMessageSize) {
			sThruSysexBuffer[sThruSysexLength++] = b;
		}
		return;
	}

	if (b == 0xf0) {
		/*  MusicDeviceSysEx expects the complete 0xf0..0xf7 framed message  */
		sThruInSysex = 1;
		sThruSysexBuffer[0] = 0xf0;
		sThruSysexLength = 1;
		return;
	}

	if (b >= 0x80) {
		/*  New channel status byte (0xf1..0xf7 system common: ignored)  */
		if (b < 0xf0) {
			int type = b & 0xf0;
			sThruRunningStatus = b;
			sThruMessage[0] = b;
			sThruBytesNeeded = (type == 0xc0 || type == 0xd0) ? 2 : 3;
			sThruBytesReceived = 1;
		}
		return;
	}

	/*  Data byte (handles running status)  */
	if (sThruBytesReceived == 0 && sThruRunningStatus != 0) {
		sThruMessage[0] = sThruRunningStatus;
		sThruBytesReceived = 1;
	}
	if (sThruBytesReceived > 0 && sThruBytesReceived < sThruBytesNeeded) {
		sThruMessage[sThruBytesReceived++] = b;
		if (sThruBytesReceived == sThruBytesNeeded) {
			ThruDispatchMessage();
			sThruBytesReceived = (sThruRunningStatus != 0) ? 1 : 0;
		}
	}
}

/*  RCD mix_out protocol: one MIDI event as a byte stream terminated by
    0xff (see rcddef.h). Used by the record screen's OUT MODE:THRU
    (mix_one/mix_two), the on-screen keyboard (mkeyb.c), and initial
    exclusive (GM reset etc.) sends. Route to the port A destination,
    falling back to the internal DLS synth when unconfigured  */
void
coremidi_mix_out(char *p)
{
	unsigned char buf[kMaxMIDIMessageSize];
	int len = 0;
	unsigned char b;

	if (p == NULL)
		return;
	CoreMIDIInitIfNeeded();

	while (len < kMaxMIDIMessageSize) {
		b = (unsigned char)*p;
		if (b == 0xff)
			break;
		buf[len++] = b;
		p++;
		if (buf[0] == 0xf0 && b == 0xf7)
			break;   /*  sysex end; the 0xff terminator follows  */
	}
	if (len == 0 || buf[0] < 0x80)
		return;

	if (buf[0] == 0xf0) {
		/*  CoreMIDI requires the complete F0..F7 framed message  */
		if (buf[len-1] != 0xf7) {
			if (len >= kMaxMIDIMessageSize)
				return;
			buf[len++] = 0xf7;
		}
		if (sDest[0] != NULL)
			CoreMIDISend(buf, len, 0, 0);
		else if (sMusicDev != NULL)
			MusicDeviceSysEx(sMusicDev, buf, len);
	} else if (buf[0] < 0xf0) {
		int need = ((buf[0] & 0xf0) == 0xc0 || (buf[0] & 0xf0) == 0xd0) ? 2 : 3;
		if (len < need)
			return;
		if (sDest[0] != NULL)
			CoreMIDISend(buf, need, 0, 0);
		else if (sMusicDev != NULL)
			MusicDeviceMIDIEvent(sMusicDev, buf[0],
								 need > 1 ? buf[1] : 0,
								 need > 2 ? buf[2] : 0, 0);
	}
	/*  0xf1..0xf7 system common messages are ignored  */
}
