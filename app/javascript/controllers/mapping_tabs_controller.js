import { Controller } from '@hotwired/stimulus'

// Any number of independent radio/select-driven toggle groups on one page (e.g. Form/YAML,
// Tabular/Non-tabular), disambiguated by data-tabs-group so they don't interfere with each
// other even when handled by one controller instance. Panels always stay mounted (same idea
// as mapping-builder's column paging) so their fields keep submitting even while hidden.
//
// Named "mapping-tabs" rather than the more obvious "tabs" because the HDI design system's
// own JS bundle (app/views/layouts/application.html.erb) already registers a Stimulus
// controller called "tabs" -- same identifier, last one registered wins, so a same-named
// controller here would silently hijack (or be hijacked by) that unrelated one.
export default class extends Controller {
  static targets = ['panel', 'activeTabField']

  show (event) {
    const { tabsGroup: group } = event.target.dataset
    const value = event.target.value

    this.panelTargets
      .filter((panel) => panel.dataset.tabsGroup === group)
      .forEach((panel) => panel.classList.toggle('hidden', panel.dataset.tab !== value))
  }

  // The Form/YAML switch itself is real hdi-tabs buttons (see show.html.erb), not form fields,
  // so clicking one never submits anything -- this just records which pane is now visible into
  // a hidden field, so whichever edit happens next reports the right side as source of truth.
  markActive (event) {
    this.activeTabFieldTarget.value = event.params.tab
  }
}
