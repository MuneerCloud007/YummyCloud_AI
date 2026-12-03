import { LightningElement, api, track, wire } from 'lwc';
import { getRecord, getFieldValue } from 'lightning/uiRecordApi';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { CloseActionScreenEvent } from 'lightning/actions';
import formFactor from '@salesforce/client/formFactor';

import savePdfToRecord from '@salesforce/apex/DocGeneratorAndEmailSender.savePdfToRecord';
import sendPdfEmail from '@salesforce/apex/DocGeneratorAndEmailSender.sendPdfEmail';
import getPdfConfig from '@salesforce/apex/DocGeneratorAndEmailSender.getPdfConfig';
import getObjectFields from '@salesforce/apex/DocGeneratorAndEmailSender.getObjectFields';
import resolveFileName from '@salesforce/apex/DocGeneratorAndEmailSender.resolveFileName';
import getInvoicePDF from '@salesforce/apex/DocGeneratorInvoice.getInvoicePDF';
import generatePDF from '@salesforce/apex/DocGeneratorHelper.generatePDF';
import getQuotePDF from '@salesforce/apex/DocGenerator.getQuotePDF';
import getOrderPDF from '@salesforce/apex/DocGeneratorOrder.getOrderPDF';
import sendQuoteInvoiceOnWhatsApp from '@salesforce/apex/WhatsAppService.sendQuoteInvoiceOnWhatsApp';

const VF_PAGE_URL = '/apex/PdfPreviewPage';

import QUOTE_NAME_FIELD from '@salesforce/schema/Quote.Name';
import QUOTE_EMAIL_FIELD from '@salesforce/schema/Quote.Email';
import QUOTE_PHONE_FIELD from '@salesforce/schema/Quote.Phone';
import QUOTE_CONTACT_NAME_FIELD from '@salesforce/schema/Quote.Contact.Name';

import INVOICE_NAME_FIELD from '@salesforce/schema/Invoice__c.Name';
const INVOICE_EMAIL_FIELD = 'Invoice__c.Email__c';
const INVOICE_PHONE_FIELD = 'INvoice__c.Phone__c';
const INVOICE_CONTACT_NAME_FIELD = 'Invoice__c.Contact_Name__r.Name';

import ORDER_NAME_FIELD from '@salesforce/schema/Order.Name';
import ORDER_EMAIL_FIELD from '@salesforce/schema/Order.CustomerAuthorizedBy.Email';
import ORDER_PHONE_FIELD from '@salesforce/schema/Order.CustomerAuthorizedBy.Phone';
import ORDER_CONTACT_NAME_FIELD from '@salesforce/schema/Order.CustomerAuthorizedBy.Name';

export default class PdfViewerInModal extends LightningElement {
    @api objectApiName;
    @api recordId;
    @api isRecordPage; // kept for page-metadata compat; runtime detection uses _detectScreenAction()

    @track isLoading           = false;
    @track isSaving            = false;
    @track isSendingOnWhatsApp = false;
    @track isSending           = false;
    @track isReady             = false;
    @track showEmailForm       = false;
    @track errorMessage        = '';
    @track showLandingScreen   = true;

    @track emailTo;
    @track emailSubject = 'Your Generated PDF';
    @track emailBody    = 'Please find the PDF attached.';
    @track phoneNumber;
    @track userName;

    @track fileNameTemplate  = '{Name}';
    @track showFieldPicker   = false;
    @track fieldPickerFilter = '';

    _allFields      = [];
    _recordName     = '';
    _base64Data     = '';
    _blobUrl        = '';
    _iframeReady    = false;
    _iframeSrcSet   = false;
    _messageHandler = null;
    // Cached after connectedCallback: true when rendered inside a quick-action modal
    _screenAction   = false;

    // ─── Context detection ────────────────────────────────────────────────────

    // Walk up the shadow-DOM tree looking for force-action-renderer, which
    // Salesforce always uses as the wrapper when rendering a ScreenAction.
    // This is the only reliable way to distinguish screen-action vs record-page
    // without @api properties (which lightning__RecordAction doesn't support).
    _detectScreenAction() {
        try {
            let node = this.template.host;
            for (let i = 0; i < 25; i++) {
                if (!node) break;
                if ((node.tagName || '').toLowerCase() === 'force-action-renderer') return true;
                const root = node.getRootNode();
                node = root instanceof ShadowRoot ? root.host : node.parentElement;
            }
        } catch (e) { /* safe default: treat as record page */ }
        return false;
    }

    // Expose as getter so the HTML template can bind to it
    get isScreenAction() { return this._screenAction; }

    // Landing screen is visible on record pages until the user clicks Create PDF
    get isLanding() {
        return !this._screenAction && this.showLandingScreen;
    }

    // ─── Environment ─────────────────────────────────────────────────────────

    get isMobile() { return formFactor === 'Small'; }

    get createPdfLabel() {
        const t = this.objectType;
        if (t === 'Invoice__c') return 'Create Invoice PDF';
        if (t === 'Quote')      return 'Create Quote PDF';
        if (t === 'Order')      return 'Create Order PDF';
        return 'Create PDF';
    }

    get landingHeading() {
        const t = this.objectType;
        if (t === 'Invoice__c') return 'Invoice PDF';
        if (t === 'Quote')      return 'Quote PDF';
        if (t === 'Order')      return 'Order PDF';
        return 'Document PDF';
    }

    get objectIcon() {
        const t = this.objectType;
        if (t === 'Quote') return 'standard:quotes';
        if (t === 'Order') return 'standard:orders';
        return 'standard:document';
    }

    // ─── Wire / field helpers ─────────────────────────────────────────────────

    get targetFields() {
        if (this.objectApiName === 'Invoice__c') {
            return [INVOICE_NAME_FIELD, INVOICE_EMAIL_FIELD, INVOICE_CONTACT_NAME_FIELD, INVOICE_PHONE_FIELD];
        } else if (this.objectApiName === 'Quote') {
            return [QUOTE_NAME_FIELD, QUOTE_EMAIL_FIELD, QUOTE_PHONE_FIELD, QUOTE_CONTACT_NAME_FIELD];
        } else if (this.objectApiName === 'Order') {
            return [ORDER_NAME_FIELD, ORDER_EMAIL_FIELD, ORDER_PHONE_FIELD, ORDER_CONTACT_NAME_FIELD];
        }
        return [];
    }

    @wire(getRecord, { recordId: '$recordId', fields: '$targetFields' })
    wiredRecord({ data, error }) {
        if (data) {
            if (this.objectApiName === 'Invoice__c') {
                this._recordName = getFieldValue(data, INVOICE_NAME_FIELD) || '';
                this.emailTo     = getFieldValue(data, INVOICE_EMAIL_FIELD) || 'yuvraj@cloudvandana.com';
                this.phoneNumber = getFieldValue(data, INVOICE_PHONE_FIELD) || '+917000890062';
                this.userName    = getFieldValue(data, INVOICE_CONTACT_NAME_FIELD)
                    || data?.fields?.Contact?.value?.fields?.Name?.value || '';
            } else if (this.objectApiName === 'Quote') {
                this._recordName = getFieldValue(data, QUOTE_NAME_FIELD) || '';
                this.emailTo     = getFieldValue(data, QUOTE_EMAIL_FIELD) || 'yuvraj@cloudvandana.com';
                this.phoneNumber = getFieldValue(data, QUOTE_PHONE_FIELD) || '+917000890062';
                this.userName    = getFieldValue(data, QUOTE_CONTACT_NAME_FIELD)
                    || data?.fields?.Contact?.value?.fields?.Name?.value || '';
            } else if (this.objectApiName === 'Order') {
                this._recordName = getFieldValue(data, ORDER_NAME_FIELD) || '';
                this.emailTo     = getFieldValue(data, ORDER_EMAIL_FIELD) || 'yuvraj@cloudvandana.com';
                this.phoneNumber = getFieldValue(data, ORDER_PHONE_FIELD) || '+917000890062';
                this.userName    = getFieldValue(data, ORDER_CONTACT_NAME_FIELD)
                    || data?.fields?.Contact?.value?.fields?.Name?.value || '';
            }
        } else if (error) {
            console.error('wiredRecord error:', JSON.stringify(error));
        }
    }

    get attachmentFileName() { return this.fileNameTemplate + '.pdf'; }

    get filteredFields() {
        if (!this.fieldPickerFilter) return this._allFields;
        const f = this.fieldPickerFilter.toLowerCase();
        return this._allFields.filter(fld =>
            fld.label.toLowerCase().includes(f) || fld.apiName.toLowerCase().includes(f)
        );
    }

    get hasFilteredFields() { return this.filteredFields.length > 0; }

    // ─── Lifecycle ────────────────────────────────────────────────────────────

    connectedCallback() {
        this._messageHandler = this._handleIframeMessage.bind(this);
        window.addEventListener('message', this._messageHandler);
        this.loadConfig();

        // Detect context now — the component is in the DOM so the ancestor
        // walk is reliable. Cache the result; it never changes for this instance.
        this._screenAction = this._detectScreenAction();

        if (this.recordId && this._screenAction) {
            // Screen action: auto-generate PDF immediately (original flow)
            this.fetchPdf();
            this.loadFields();
        }
        // Record page: wait for the user to click the Create PDF button
    }

    disconnectedCallback() {
        window.removeEventListener('message', this._messageHandler);
    }

    renderedCallback() {
        if (!this._iframeSrcSet) {
            const iframe = this.template.querySelector('.pdf-preview-iframe');
            if (iframe) {
                iframe.setAttribute('src', VF_PAGE_URL);
                this._iframeSrcSet = true;
            }
        }
    }

    // ─── Config / fields ──────────────────────────────────────────────────────

    async loadConfig() {
        try {
            const config = await getPdfConfig();
            if (config.emailSubject) this.emailSubject = config.emailSubject;
            if (config.emailBody)    this.emailBody    = config.emailBody;
        } catch (e) {
            console.log('loadConfig error: ' + (e.body?.message || e.message));
        }
    }

    async loadFields() {
        try {
            const fields = await getObjectFields({ objectName: this.objectType });
            this._allFields = [...fields].sort((a, b) => a.label.localeCompare(b.label));
        } catch (e) {
            console.log('loadFields error: ' + (e.body?.message || e.message));
        }
    }

    // ─── Iframe messaging ─────────────────────────────────────────────────────

    _handleIframeMessage(event) {
        if (event.data && event.data.type === 'PDF_VIEWER_READY') {
            this._iframeReady = true;
            this._trySendPdfToIframe();
        }
    }

    _trySendPdfToIframe() {
        if (!this._iframeReady || !this._base64Data) return;
        const iframe = this.template.querySelector('.pdf-preview-iframe');
        if (iframe && iframe.contentWindow) {
            iframe.contentWindow.postMessage({ type: 'PDF_BASE64', base64: this._base64Data }, '*');
        }
    }

    // ─── Object type ──────────────────────────────────────────────────────────

    get objectType() {
        if (!this.recordId) return null;
        const prefix = this.recordId.substring(0, 3);
        if (prefix === '0Q0') return 'Quote';
        if (prefix === 'a00') return 'Invoice__c';
        if (prefix === '801') return 'Order';
        return 'Unknown';
    }

    // ─── Landing screen handlers ──────────────────────────────────────────────

    handleCreatePdf() {
        this.showLandingScreen = false;
        this.loadFields();
        this.fetchPdf();
    }

    handleBackToLanding() {
        this._resetPdfState();
    }

    _resetPdfState() {
        this.showLandingScreen = true;
        this.isReady           = false;
        this.errorMessage      = '';
        this.showEmailForm     = false;
        this._base64Data       = '';
        this._blobUrl          = '';
        this._iframeSrcSet     = false;
        this._iframeReady      = false;
    }

    // ─── PDF generation ───────────────────────────────────────────────────────

    async fetchPdf() {
        this.isLoading    = true;
        this.errorMessage = '';
        try {
            const base64 = await this.startPDFGeneration();
            if (!base64) {
                if (!this.errorMessage) this.errorMessage = 'Failed to generate PDF.';
                return;
            }
            this._base64Data = base64;
            this._blobUrl    = this._buildBlobUrl(base64);
            this.isReady     = true;
            this._trySendPdfToIframe();
        } catch (error) {
            this.errorMessage = error.body?.message || error.message || 'Failed to generate PDF.';
            console.log('fetchPdf error: ' + this.errorMessage);
        } finally {
            this.isLoading = false;
        }
    }

    async startPDFGeneration() {
        const objectName = this.objectType;
        if (!objectName || objectName === 'Unknown') {
            this.errorMessage = 'PDF generation is not supported for this record type.';
            return null;
        }
        const reqBody = await this.loadData(objectName);
        if (!reqBody) {
            if (!this.errorMessage) this.errorMessage = 'Unexpected error while querying data!';
            return null;
        }
        if (reqBody === 'OPP_NOT_FOUND') {
            this.errorMessage = 'No opportunity record found for the invoice!';
            return null;
        }
        let endpoint;
        if (objectName === 'Invoice__c') endpoint = '/invoice/generate';
        else if (objectName === 'Quote') endpoint = '/quote/generate';
        else if (objectName === 'Order') endpoint = '/order/generate';
        if (!endpoint) {
            this.errorMessage = 'PDF generation not supported for this object!';
            return null;
        }
        return this.getBase64Data(reqBody, endpoint);
    }

    async getBase64Data(reqBody, endpoint) {
        try {
            const result = await generatePDF({ reqBody, endpoint });
            return Array.isArray(result) ? result[0] : result;
        } catch (error) {
            console.log('generatePDF error: ' + (error?.body?.message || error?.message));
            return null;
        }
    }

    async loadData(objectName) {
        try {
            if (objectName === 'Invoice__c') return await getInvoicePDF({ invoiceIds: [this.recordId] });
            if (objectName === 'Quote')      return await getQuotePDF({ quoteIds: [this.recordId] });
            if (objectName === 'Order')      return await getOrderPDF({ orderIds: [this.recordId] });
            return null;
        } catch (error) {
            console.log('loadData error: ' + (error?.body?.message || error?.message));
            return null;
        }
    }

    // ─── File name / field picker ─────────────────────────────────────────────

    handleFileNameInput(event) {
        const val = event.target.value;
        this.fileNameTemplate = val;
        const slashIdx = val.lastIndexOf('/');
        if (slashIdx !== -1 && slashIdx === val.length - 1) {
            this.showFieldPicker   = true;
            this.fieldPickerFilter = '';
        } else if (slashIdx !== -1 && this.showFieldPicker) {
            this.fieldPickerFilter = val.substring(slashIdx + 1);
        } else {
            this.showFieldPicker   = false;
            this.fieldPickerFilter = '';
        }
    }

    handleFileNameBlur() {
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(() => { this.showFieldPicker = false; }, 150);
    }

    handleFieldSelect(event) {
        const apiName  = event.currentTarget.dataset.apiName;
        const slashIdx = this.fileNameTemplate.lastIndexOf('/');
        this.fileNameTemplate  = this.fileNameTemplate.substring(0, slashIdx) + '{' + apiName + '}';
        this.showFieldPicker   = false;
        this.fieldPickerFilter = '';
    }

    // ─── Action handlers ──────────────────────────────────────────────────────

    async handleDownload() {
        let fileName = this.fileNameTemplate;
        try {
            fileName = await resolveFileName({
                recordId: this.recordId, template: this.fileNameTemplate, objectName: this.objectType
            }) || 'Document';
        } catch (e) { /* use fileNameTemplate as fallback */ }

        if (this.isMobile) {
            // <a download> + click() is blocked in iOS/Android WebViews.
            // window.open hands the blob URL to the OS native PDF viewer.
            window.open(this._blobUrl, '_blank');
        } else {
            const link = document.createElement('a');
            link.href     = this._blobUrl;
            link.download = fileName + '.pdf';
            link.click();
        }
    }

    async handleSave() {
        this.isSaving = true;
        try {
            let fileName;
            try {
                fileName = await resolveFileName({
                    recordId: this.recordId, template: this.fileNameTemplate, objectName: this.objectType
                }) || 'Document';
            } catch (e) { console.log('resolveFileName FAILED: ' + JSON.stringify(e.body)); throw e; }
            try {
                await savePdfToRecord({ recordId: this.recordId, base64Data: this._base64Data, fileName });
            } catch (e) { console.log('savePdfToRecord FAILED: ' + JSON.stringify(e.body)); throw e; }

            this.dispatchEvent(new ShowToastEvent({ title: 'Success', message: 'PDF saved to record Files.', variant: 'success' }));
            if (this._screenAction) {
                this.dispatchEvent(new CloseActionScreenEvent());
            } else {
                this._resetPdfState();
            }
        } catch (error) {
            const msg = error.body?.message || error.body?.exceptionType || error.message || 'Could not save PDF.';
            this.dispatchEvent(new ShowToastEvent({ title: 'Save Failed', message: msg, variant: 'error' }));
        } finally {
            this.isSaving = false;
        }
    }

    async handleSendOnWhatsApp() {
        this.isSendingOnWhatsApp = true;
        try {
            let fileName;
            try {
                fileName = await resolveFileName({
                    recordId: this.recordId, template: this.fileNameTemplate, objectName: this.objectType
                }) || 'Document';
            } catch (e) { console.log('resolveFileName FAILED: ' + JSON.stringify(e.body)); throw e; }

            try {
                await savePdfToRecord({ recordId: this.recordId, base64Data: this._base64Data, fileName });
                const templateName = this.objectType === 'Invoice__c' ? 'invoice_one' : 'quotation_one';
                const templateCode = this.objectType === 'Invoice__c' ? 'en_US' : 'en';
                await sendQuoteInvoiceOnWhatsApp({
                    toPhone: this.phoneNumber || "917000890062",
                    templateName,
                    templateCode,
                    pdfFileName: fileName,
                    pdfBase64: this._base64Data,
                    userName: this.userName || 'there'
                });
            } catch (e) { console.log('sendTemplateMessage FAILED: ' + JSON.stringify(e.body)); throw e; }

            this.dispatchEvent(new ShowToastEvent({ title: 'Success', message: 'PDF sent successfully!', variant: 'success' }));
            if (this._screenAction) {
                this.dispatchEvent(new CloseActionScreenEvent());
            } else {
                this._resetPdfState();
            }
        } catch (error) {
            const msg = error.body?.message || error.body?.exceptionType || error.message || 'There was an error while sending PDF!';
            this.dispatchEvent(new ShowToastEvent({ title: 'Send on WhatsApp failed!', message: msg, variant: 'error' }));
        } finally {
            this.isSendingOnWhatsApp = false;
        }
    }

    handleShowEmailForm() { this.showEmailForm = true; }

    handleHideEmailForm() {
        this.showEmailForm = false;
        this._iframeSrcSet = false;
        this._iframeReady  = false;
    }

    handleEmailFieldChange(event) {
        this[event.target.dataset.field] = event.target.value;
    }

    async handleSendEmail() {
        if (!this.emailTo) {
            this.dispatchEvent(new ShowToastEvent({ title: 'Validation', message: 'Please enter a recipient email address.', variant: 'warning' }));
            return;
        }
        this.isSending = true;
        try {
            const fileName = await resolveFileName({
                recordId: this.recordId, template: this.fileNameTemplate, objectName: this.objectType
            }) || 'Document';
            await savePdfToRecord({ recordId: this.recordId, base64Data: this._base64Data, fileName });
            await sendPdfEmail({ recordId: this.recordId, toAddresses: this.emailTo, subject: this.emailSubject, body: this.emailBody, base64Data: this._base64Data, fileName });
            this.dispatchEvent(new ShowToastEvent({ title: 'Success', message: `PDF saved to Files and sent to ${this.emailTo}`, variant: 'success' }));
            if (this._screenAction) {
                this.dispatchEvent(new CloseActionScreenEvent());
            } else {
                this._resetPdfState();
            }
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({ title: 'Failed', message: error.body?.message || error.message || 'Could not save or send PDF.', variant: 'error' }));
        } finally {
            this.isSending = false;
        }
    }

    // ─── Utility ──────────────────────────────────────────────────────────────

    _buildBlobUrl(base64) {
        const byteChars = atob(base64);
        const byteNums  = new Uint8Array(byteChars.length);
        for (let i = 0; i < byteChars.length; i++) byteNums[i] = byteChars.charCodeAt(i);
        return URL.createObjectURL(new Blob([byteNums], { type: 'application/pdf' }));
    }
}