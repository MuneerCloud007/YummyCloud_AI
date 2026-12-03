import { LightningElement, api, track } from 'lwc';
import { FlowNavigationFinishEvent } from 'lightning/flowSupport';
import getInvoicePDF from '@salesforce/apex/DocGeneratorInvoice.getInvoicePDF';
import generatePDF from '@salesforce/apex/DocGeneratorHelper.generatePDF';
import getQuotePDF from '@salesforce/apex/DocGenerator.getQuotePDF';

export default class PdfViewerNew extends LightningElement {
    @api availableActions = [];
    @api recordId;
    @api objectName;
    @api reqBody;
    @api errorMessage;
    @api base64Data;
    @track isLoading = false;
    @api isCancelled = false;

    // Automatically runs when the Flow screen loads
    connectedCallback() {
        // console.log('Object name -> '+this.objectName);

        if (this.recordId) {
            this.startPDFGeneration(this.recordId, this.objectName);
        }
    }

    async startPDFGeneration(recordId, objectName) {
        try{
            this.isLoading = true;
        let reqBody = await this.loadData(recordId, objectName);

        if(this.isCancelled) return;

        if(!reqBody){
            this.errorMessage = 'Unexpected error while querying data!';
            return;
        }
        if(reqBody==='OPP_NOT_FOUND'){
            this.errorMessage = 'No opportunity record found for the invoice!';
            return;
        }

        if(this.isCancelled) return;

        let endpoint = objectName==='Invoice__c' ? '/invoice/generate' : '/quote/generate';
        let base64Data = await this.getBase64Data(reqBody, endpoint);

        // console.log(JSON.stringify(base64Data).slice(0, 5));
        if(!base64Data || JSON.stringify(base64Data).slice(0, 5)!=='["JVB'){
            this.errorMessage = base64Data || 'Unexpected error while generating pdf!';
            return;
        }

        if(this.isCancelled) return;

        this.openPdf(base64Data);
        }
        catch(error){
            console.log('Error in startPDFGeneration: ', error?.message);
        }
        finally{
            this.isLoading = false;
        }
    }

    async getBase64Data(reqBody, endpoint) {
        let response;
        await generatePDF({ reqBody: reqBody, endpoint: endpoint })
        .then(data=> {
            response = data;
            // console.log('Data: ', data);
        })
        .catch(error=> {
            console.log('Error in generatePDF: ', error);
        })

        return response;
    }

    async loadData(recordId, objectName) {
        let response;
            if(objectName==='Invoice__c'){
                await getInvoicePDF({ invoiceIds: [recordId] })
                .then(data=> {
                    response = data;
                })
                .catch(error=> {
                    console.log('Error in getInvoicePDF: ', error);
                })
            }
            else if (objectName==='Quote'){
                await getQuotePDF({ quoteIds: [recordId] })
                .then(data=> {
                    response = data;
                })
                .catch(error=> {
                    console.log('Error in getQuotePDF: ', error);
                })
            }

            return response;
    }

    openPdf(base64Data) {
        try {
            const byteCharacters = atob(base64Data);
            const byteNumbers = new Array(byteCharacters.length);
            for (let i = 0; i < byteCharacters.length; i++) {
                byteNumbers[i] = byteCharacters.charCodeAt(i);
            }
            const byteArray = new Uint8Array(byteNumbers);
            const blob = new Blob([byteArray], { type: 'application/pdf' });
            
            const fileURL = URL.createObjectURL(blob);
            window.open(fileURL, '_blank');

            // Close flow screen
            // console.log('Closing flow popup screen.');
            // console.log('Actions: ', this.availableActions.find(action => action === 'NEXT'));
            // console.log('Actions: ', this.availableActions.find(action => action === 'FINISH'));
            const navigateFinishEvent = new FlowNavigationFinishEvent();
            this.dispatchEvent(navigateFinishEvent);
        } catch (e) {
            console.error('Error decoding PDF:', e);
        }
    }

    disconnectedCallback() {
        this.isCancelled = true;
    }
}