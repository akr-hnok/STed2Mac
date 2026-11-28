/*
 *  rcp_player.h
 *  STed2_aqua
 *
 *  Created by Toshi Nagata on Tue Jun 10 2003.
 *  Copyright (c) 2003 Toshi Nagata. All rights reserved.
 *
 */

#ifndef __rcp_player_h__
#define __rcp_player_h__

#define kMaxMIDIMessageLength 256

extern double rcpplayer_step_to_microseconds(long step);
extern int rcpplayer_next_midi_event(long *step, unsigned char **ptr, int *length, int *port);
extern int rcpplayer_init(unsigned char *data_ptr, long data_length);

/*  Clock accessors for driving the RCD status fields (Nov.29.2026)  */
extern int  rcpplayer_timebase(void);
extern long rcpplayer_current_tempo_us(void);
extern long rcpplayer_step_at_microseconds(double us, int timebase);

#endif
