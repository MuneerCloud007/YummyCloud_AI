import { api } from 'lwc';
import LightningModal from 'lightning/modal';
import getAddableOptions from '@salesforce/apex/DayPlanController.getAddableOptions';
import addVisits from '@salesforce/apex/DayPlanController.addVisits';

const TYPES = [
    { value: 'Account', label: 'Accounts', icon: 'standard:account', search: 'Search accounts by name or city...' },
    { value: 'Lead', label: 'Leads', icon: 'standard:lead', search: 'Search leads by name, company or city...' }
];

/**
 * "Add Visits" window of the Day Plan record page, opened from c-day-plan-visits.
 * Lists Accounts and open Leads that are not in the plan yet, with checkboxes;
 * Add saves the ticked ones as Day Plan Visits after the existing ones.
 * Closes with the number of visits added (undefined when cancelled).
 */
export default class DayPlanAddVisits extends LightningModal {
    @api planId;
    @api subtitle;

    options = [];
    loading = true;
    saving = false;
    errorMessage;
    activeType = 'Account';
    searchTerm = '';
    selected = {};

    connectedCallback() {
        this.loadOptions();
    }

    renderedCallback() {
        // "Select all" shows a dash when only some of the shown rows are ticked.
        const selectAll = this.template.querySelector('.select-all');
        if (selectAll) {
            selectAll.indeterminate = this.someShownSelected && !this.allShownSelected;
        }
    }

    async loadOptions() {
        this.loading = true;
        try {
            this.options = await getAddableOptions({ planId: this.planId });
            this.errorMessage = undefined;
        } catch (error) {
            this.errorMessage = error?.body?.message || 'Could not load Accounts and Leads.';
        }
        this.loading = false;
    }

    get tabs() {
        return TYPES.map((type) => {
            const active = type.value === this.activeType;
            return {
                ...type,
                count: this.options.filter((option) => option.objectApiName === type.value).length,
                selected: String(active),
                className: active ? 'tab tab_active' : 'tab'
            };
        });
    }

    get searchPlaceholder() {
        return TYPES.find((type) => type.value === this.activeType).search;
    }

    get shownOptions() {
        const term = this.searchTerm.trim().toLowerCase();
        return this.options.filter(
            (option) =>
                option.objectApiName === this.activeType &&
                (!term || `${option.name} ${option.detail || ''}`.toLowerCase().includes(term))
        );
    }

    get rows() {
        const icon = TYPES.find((type) => type.value === this.activeType).icon;
        return this.shownOptions.map((option) => {
            const checked = !!this.selected[option.recordId];
            return { ...option, icon, checked, className: checked ? 'row row_checked' : 'row' };
        });
    }

    get hasRows() {
        return this.shownOptions.length > 0;
    }

    get shownLabel() {
        return `${this.shownOptions.length} shown`;
    }

    get emptyText() {
        const noun = this.activeType === 'Account' ? 'accounts' : 'leads';
        return this.searchTerm.trim() ? `No ${noun} match your search.` : `All ${noun} are already in this plan.`;
    }

    get hintText() {
        return `${this.activeType === 'Account' ? 'Accounts' : 'Leads'} already in this plan are not listed.`;
    }

    get allShownSelected() {
        const shown = this.shownOptions;
        return shown.length > 0 && shown.every((option) => this.selected[option.recordId]);
    }

    get someShownSelected() {
        return this.shownOptions.some((option) => this.selected[option.recordId]);
    }

    get selectedIds() {
        return Object.keys(this.selected).filter((id) => this.selected[id]);
    }

    get selectedSummary() {
        const ids = new Set(this.selectedIds);
        const accounts = this.options.filter((o) => o.objectApiName === 'Account' && ids.has(o.recordId)).length;
        const leads = ids.size - accounts;
        return `Selected: ${accounts} Account${accounts === 1 ? '' : 's'} · ${leads} Lead${leads === 1 ? '' : 's'}`;
    }

    get addLabel() {
        const count = this.selectedIds.length;
        return count ? `Add (${count})` : 'Add';
    }

    get addDisabled() {
        return this.saving || this.loading || this.selectedIds.length === 0;
    }

    handleTab(event) {
        this.activeType = event.currentTarget.dataset.type;
        this.searchTerm = '';
    }

    handleSearch(event) {
        this.searchTerm = event.target.value || '';
    }

    handleCheck(event) {
        const id = event.target.dataset.id;
        this.selected = { ...this.selected, [id]: event.target.checked };
    }

    handleSelectAll(event) {
        const next = { ...this.selected };
        this.shownOptions.forEach((option) => {
            next[option.recordId] = event.target.checked;
        });
        this.selected = next;
    }

    handleCancel() {
        this.close();
    }

    async handleAdd() {
        this.saving = true;
        this.disableClose = true;
        this.errorMessage = undefined;
        try {
            const added = await addVisits({ planId: this.planId, visitRecordIds: this.selectedIds });
            this.disableClose = false;
            this.close(added);
        } catch (error) {
            this.errorMessage = error?.body?.message || 'Could not add the visits.';
            this.saving = false;
            this.disableClose = false;
        }
    }
}