import { T } from '../lib/temps'
import { useApp } from '../state/store'

/** The large figure of a conditions card, with the other scale smaller under it when both are wanted. */
export function BigTemp({ c }: Readonly<{ c: number | null | undefined }>) {
  const temps = useApp((s) => s.temps)
  const second = T.second(c, temps)
  return (
    <div className="cond-temps">
      <span className="cond-temp">{T.big(c, temps)}</span>
      {second && <span className="cond-temp2 muted">{second}</span>}
    </div>
  )
}

/** An hour card's temperature. With both scales every card keeps the second line, so the strip's height never changes. */
export function HourTemp({ c }: Readonly<{ c: number | null | undefined }>) {
  const temps = useApp((s) => s.temps)
  return (
    <>
      <span className="hour-temp">{T.big(c, temps)}</span>
      {temps.both && <span className="hour-temp2 muted">{T.second(c, temps)}</span>}
    </>
  )
}
