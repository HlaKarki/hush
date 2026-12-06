import { expect, test } from "bun:test";
import { speakersIn } from "./speaker";

// Two audio-out assertions from `pmset -g assertions` on this Mac on Nov 21 2026, kept whole, since pmset names the process only by pid.
const sample = `   pid 792(coreaudiod): [0x0010b45700018543] 00:20:23 PreventUserIdleSystemSleep named: "com.apple.audio.AVVCAggregateDevice-987-16807.context.preventuseridlesleep"
	Created for PID: 987.
	Resources: audio-out BuiltInSpeakerDevice
   pid 792(coreaudiod): [0x0010b45600018722] 00:20:23 PreventUserIdleSystemSleep named: "com.apple.audio.BuiltInSpeakerDevice.context.preventuseridlesleep"
	Created for PID: 95916.
	Resources: audio-out BuiltInSpeakerDevice
`;

test("a process coreaudiod plays for counts as holding the speaker", () => {
  expect(speakersIn(sample, [100, 95916, 200])).toEqual([95916]);
  expect(speakersIn(sample, [987])).toEqual([987]);
});

test("a pid that only ends or starts like a listed one doesn't count, and neither does coreaudiod itself", () => {
  expect(speakersIn(sample, [5916, 9591, 959160, 98, 792])).toEqual([]);
});
