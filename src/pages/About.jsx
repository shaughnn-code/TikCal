import InfoPage, { H2 } from '../components/InfoPage.jsx'
import Seo from '../components/Seo.jsx'
import InstagramBadge from '../components/InstagramBadge.jsx'

export default function About() {
  return (
    <InfoPage kicker="ABOUT" title="One calendar for every night out.">
      <Seo
        title="About"
        path="/about"
        description="TikCal is an NYC concert discovery app that pulls every show you're tracking into one calendar and shows when your crew is free to go out."
      />
      <p>
        TikCal pulls every show you're tracking — across every ticket source — into a single
        calendar, then lets you see what your crew is hitting so you never miss a night out.
      </p>

      <H2>Why we built it</H2>
      <p>
        Tickets live in a dozen apps and inboxes. Your friends' plans live somewhere else entirely.
        TikCal is the one place they come together, so making plans is about deciding, not digging.
      </p>

      <H2>What's next</H2>
      <p>
        We're just getting started. Have an idea or a source we should support? We'd love to hear it.
      </p>

      <H2>Follow along</H2>
      <p>Show drops, crew nights and what's coming up in NYC.</p>
      <InstagramBadge />
    </InfoPage>
  )
}
