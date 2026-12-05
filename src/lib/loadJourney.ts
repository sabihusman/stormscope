/**
 * The door to the journey pipeline, kept outside the journey chunk on purpose: this file is all the entry bundle
 * holds, and the chunk itself (routing, forecast-at-ETA, hazards, pavement sensors) downloads on the first call.
 * The loader used to live in journeyBundle.ts, which the chunk rule puts inside the chunk, so the page had to
 * fetch the whole chunk on every open just to get the function that fetches it.
 */
export type JourneyModules = typeof import('./journeyBundle')
let pending: Promise<JourneyModules> | null = null
/** Loads (once) and returns the journey modules. */
export const loadJourney = (): Promise<JourneyModules> => (pending ??= import('./journeyBundle'))
