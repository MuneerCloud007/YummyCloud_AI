public class WhatsAppService {

    private static final String VERSION          = 'v25.0';
    private static final String BASE_URL         = 'https://graph.facebook.com/';
    private static final String TEMPLATE_LEAD    = 'new_lead_creation_template_message_v1';
    private static final String TEMPLATE_QUOTE   = 'quotation_one';
    private static final String TEMPLATE_INVOICE   = 'invoice_one';
	private static final String CRLF           = '\r\n';
    private static final String whatsappToken   = 'EAAMF9lXl17oBSEPNa2zJEDouYCFipaunDNyTYvBLurozVfqqQQLPUqdielLWSIQ0qlnOn7v7B6ivCODCZAKiPoVoCA2ydt59NuGSEZBa4ZBxinxFedxboTU1bJ12OZA1HYw8yDy4HEUsWtDiQ59g5nN1kvj9zZBwNL0X49Herwpc140FdRElfHo7B87cer9Il4AZDZD'; // config.WhatsApp_Token__c;
    private static final String phoneNumberId   = '1330999050090984'; // '1097949453406259'; // config.Phone_Number_ID__c;

    public class WhatsAppException extends Exception {}

    // ---------------------------------------------------------------------------
    // Inner classes (request / response wrappers)
    // ---------------------------------------------------------------------------

    public class WhatsAppRequest {
        public String toPhone;
        public String templateName;
        public String templateCode;
        public String userName;
        public String serviceName;
        public String pdfUrl;
        public String pdfFileName;
        public String pdfBase64;
        public String companyName;
    }

    public class WhatsAppResponse {
        public Boolean success;
        public String  responseBody;
        public String  errorMessage;
    }

    // ---------------------------------------------------------------------------
    // Public method
    // ---------------------------------------------------------------------------

    /**
     * Sends a WhatsApp template message.
     * Must be called from an async context (Future / Queueable / Batch) because
     * Apex callouts are not allowed mid-transaction from synchronous DML flows.
     */
    
    public class FlowInput {
        @InvocableVariable(label='To Phone' description='Recipient phone with country code e.g. 919876543210' required=true)
        public String toPhone;

        @InvocableVariable(label='Template Name' description='WhatsApp template name registered in Meta' required=true)
        public String templateName;

        @InvocableVariable(label='Template Language Code' description='Defaults to en_US')
        public String templateCode;

        @InvocableVariable(label='Contact / Lead Name' description='Replaces {{name}} in the template body')
        public String userName;

        @InvocableVariable(label='Service Name' description='Replaces {{service_name}} – lead template only')
        public String serviceName;

        @InvocableVariable(label='PDF URL' description='Publicly accessible URL of the PDF – required for quote template')
        public String pdfUrl;

        @InvocableVariable(label='PDF File Name' description='Filename shown to the recipient e.g. quote.pdf')
        public String pdfFileName;

        @InvocableVariable(label='Company Name' description='Company name')
        public String companyName;
    }

    public class FlowOutput {
        @InvocableVariable(label='Success')
        public Boolean success;

        @InvocableVariable(label='Error Message')
        public String errorMessage;
    }
    
    @InvocableMethod(
        label='Send WhatsApp Template Message'
        description='Sends a WhatsApp template message via the Meta Graph API. Call from a Screen Flow action on any record page.'
        callout=true
    )
    public static List<FlowOutput> sendWhatsAppFromFlow(List<FlowInput> inputs) {
        List<FlowOutput> outputs = new List<FlowOutput>();

        for (FlowInput input : inputs) {
            WhatsAppRequest req = new WhatsAppRequest();
            req.toPhone      = input.toPhone;
            req.templateName = input.templateName;
            req.templateCode = input.templateCode;
            req.userName     = input.userName;
            req.serviceName  = input.serviceName;
            req.pdfUrl       = input.pdfUrl;
            req.pdfFileName  = input.pdfFileName;

            WhatsAppResponse resp = sendTemplateMessage(req);

            FlowOutput out = new FlowOutput();
            out.success      = resp.success;
            out.errorMessage = resp.errorMessage;
            outputs.add(out);
        }

        return outputs;
    }
    
    @AuraEnabled
    public static WhatsAppResponse sendQuoteInvoiceOnWhatsApp(
        String toPhone,
        String templateName,
        String templateCode,
        String pdfUrl,
        String pdfFileName,
        String pdfBase64,
        String userName
    ) {
        WhatsAppRequest request = new WhatsAppRequest();
        request.toPhone = toPhone;
        request.templateName = templateName;
        request.templateCode = templateCode;
        request.pdfUrl = pdfUrl;
        request.pdfFileName = pdfFileName;
        request.pdfBase64 = pdfBase64;
        request.userName = userName;
        
        system.debug('Sending message on whatsapp!');
        system.debug(toPhone + ' --------- ' + templateName);
        
        if(templateName == 'enquiry_received') {
            system.debug('Sending enquiry received message to lead!');
            return sendEnquiryReceivedWhatsAppMessageToLead(request);
        }
        
        system.debug('Sending quote/invoice message to client!');
        return sendTemplateMessage(request);
    }
    
    public static WhatsAppResponse callWhatsAppAPI(Map<String, Object> payload) {
        // --- retrieve credentials from Custom Metadata ---
        // Replace this block with Named Credential if preferred.
        // WhatsApp_Config__mdt config = WhatsApp_Config__mdt.getInstance('Default');

        String endpoint = BASE_URL + VERSION + '/' + phoneNumberId + '/messages';
        system.debug('Endpoint -> ' + endpoint);

        HttpRequest httpReq = new HttpRequest();
        httpReq.setEndpoint(endpoint);
        httpReq.setMethod('POST');
        httpReq.setHeader('Authorization', 'Bearer ' + whatsappToken);
        httpReq.setHeader('Content-Type', 'application/json');
        httpReq.setBody(JSON.serialize(payload));
        httpReq.setTimeout(30000);

        WhatsAppResponse result = new WhatsAppResponse();
        try {
            HttpResponse httpResp = new Http().send(httpReq);
            system.debug('Send on whatsapp api response -> '+ httpResp.getStatusCode());
            system.debug('Whatsapp api response body -> '+ httpResp.getBody());
            
            if (httpResp.getStatusCode() >= 200 && httpResp.getStatusCode() < 300) {
                result.success      = true;
                result.responseBody = httpResp.getBody();
            } else {
                result.success      = false;
                result.errorMessage = httpResp.getBody();
            }
        } catch (Exception e) {
            result.success      = false;
            result.errorMessage = e.getMessage();
            system.debug('Error while sending message on whatsapp -> '+ e.getMessage());
        }

        return result;
    }
    
    public static WhatsAppResponse sendEnquiryReceivedWhatsAppMessageToLead(WhatsAppRequest request){
        List<Object> components = new List<Object>();

        List<Object> bodyParams = new List<Object>{
            new Map<String, Object>{
                'type'           => 'text',
                'text'           => String.isBlank(request.userName) ? 'there' : request.userName,
                'parameter_name' => 'user_name'
            },
            new Map<String, Object>{
                'type'           => 'text',
                'text'           => String.isBlank(request.companyName) ? 'us' : request.companyName,
                'parameter_name' => 'company_name'
            },
            new Map<String, Object>{
                'type'           => 'text',
                'text'           => String.isBlank(request.serviceName) ? 'one of our services' : request.serviceName,
                'parameter_name' => 'enquriy_name'
            }
        };

        components.add(new Map<String, Object>{
            'type'       => 'body',
            'parameters' => bodyParams
        });
        
        Map<String, Object> payload = new Map<String, Object>{
            'messaging_product' => 'whatsapp',
            'to'               => request.toPhone,
            'type'             => 'template',
            'template'         => new Map<String, Object>{
                'name'       => request.templateName,
                'language'   => new Map<String, Object>{
                    'code' => String.isBlank(request.templateCode) ? 'en_US' : request.templateCode
                },
                'components' => components
            }
        };
        
        return callWhatsAppAPI(payload);
    }
    
    public static WhatsAppResponse sendTemplateMessage(WhatsAppRequest request) {
        // --- validation ---
        if (String.isBlank(request.toPhone) || String.isBlank(request.templateName)) {
            return errorResponse('Missing required fields: toPhone, templateName');
        }

        Boolean hasUrl    = !String.isBlank(request.pdfUrl);
        Boolean hasBase64 = !String.isBlank(request.pdfBase64);

        if (request.templateName == TEMPLATE_QUOTE && !hasUrl && !hasBase64) {
            return errorResponse('pdfUrl or pdfBase64 is required for ' + TEMPLATE_QUOTE);
        }
        
        // Upload base64 to WhatsApp Media API and get media_id
        String mediaId;
        if (hasBase64) {
            try { 
                String mimeType = 'application/pdf'; // String.isBlank(request.pdfMimeType) ? 'application/pdf' : request.pdfMimeType;
                String fileName = String.isBlank(request.pdfFileName) ? 'document.pdf'   : request.pdfFileName;
                mediaId = uploadMedia(request.pdfBase64, mimeType, fileName, whatsappToken, phoneNumberId);
            } catch (Exception e) {
                return errorResponse('Media upload failed: ' + e.getMessage());
            }
        }

        // --- build components list ---
        List<Object> components = buildComponents(request, mediaId);

        // --- build full payload ---
        Map<String, Object> payload = new Map<String, Object>{
            'messaging_product' => 'whatsapp',
            'to'               => request.toPhone,
            'type'             => 'template',
            'template'         => new Map<String, Object>{
                'name'       => request.templateName,
                'language'   => new Map<String, Object>{
                    'code' => String.isBlank(request.templateCode) ? 'en_US' : request.templateCode
                },
                'components' => components
            }
        };
            
        return callWhatsAppAPI(payload);

        // --- HTTP callout ---
        /*
        String endpoint = BASE_URL + VERSION + '/' + phoneNumberId + '/messages';
        system.debug('Endpoint -> ' + endpoint);

        HttpRequest httpReq = new HttpRequest();
        httpReq.setEndpoint(endpoint);
        httpReq.setMethod('POST');
        httpReq.setHeader('Authorization', 'Bearer ' + whatsappToken);
        httpReq.setHeader('Content-Type', 'application/json');
        httpReq.setBody(JSON.serialize(payload));
        httpReq.setTimeout(30000);

        WhatsAppResponse result = new WhatsAppResponse();
        try {
            HttpResponse httpResp = new Http().send(httpReq);
            system.debug('Send on whatsapp api response -> '+ httpResp.getStatusCode());
            system.debug('Whatsapp api response body -> '+ httpResp.getBody());
            
            if (httpResp.getStatusCode() >= 200 && httpResp.getStatusCode() < 300) {
                result.success      = true;
                result.responseBody = httpResp.getBody();
            } else {
                result.success      = false;
                result.errorMessage = httpResp.getBody();
            }
        } catch (Exception e) {
            result.success      = false;
            result.errorMessage = e.getMessage();
            system.debug('Error while sending message on whatsapp -> '+ e.getMessage());
        }

        return result;
		*/
    }

    // ---------------------------------------------------------------------------
    // Private helpers
    // ---------------------------------------------------------------------------
	
    private static String uploadMedia(String base64File, String mimeType, String fileName,
                                      String token, String phoneId) {
        String boundary = 'CVBoundary' + String.valueOf(DateTime.now().getTime());

        HttpRequest req = new HttpRequest();
        req.setEndpoint(BASE_URL + VERSION + '/' + phoneId + '/media');
        req.setMethod('POST');
        req.setHeader('Authorization', 'Bearer ' + token);
        req.setHeader('Content-Type', 'multipart/form-data; boundary=' + boundary);
        req.setBodyAsBlob(buildMultipartBlob(boundary, base64File, mimeType, fileName));
        req.setTimeout(60000);

        HttpResponse resp = new Http().send(req);
        if (resp.getStatusCode() >= 200 && resp.getStatusCode() < 300) {
            Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(resp.getBody());
            return (String) body.get('id');
        }
        throw new WhatsAppException(resp.getBody());
    }

    // ---------------------------------------------------------------------------
    // Private: build multipart/form-data body Blob
    //
    // Apex has no native Blob concatenation, so we use the base64 alignment trick:
    //   base64(A || B) == base64(A) + base64(B)  when  len(A) % 3 == 0
    //
    // Steps:
    //   1. Pad the text preamble to a 3-byte boundary via an X-Pad header.
    //   2. If the file byte count is NOT divisible by 3, bridge the last partial
    //      group with the opening bytes of the end boundary using hex concatenation.
    //   3. Concatenate all base64 segments and decode once to produce the final Blob.
    // ---------------------------------------------------------------------------

    private static Blob buildMultipartBlob(String boundary, String base64File,
                                           String mimeType, String fileName) {
        // Text preamble — everything before the binary file data
        String preamble =
            '--' + boundary + CRLF +
            'Content-Disposition: form-data; name="messaging_product"' + CRLF + CRLF +
            'whatsapp' + CRLF +
            '--' + boundary + CRLF +
            'Content-Disposition: form-data; name="type"' + CRLF + CRLF +
            mimeType + CRLF +
            '--' + boundary + CRLF +
            'Content-Disposition: form-data; name="file"; filename="' + fileName + '"' + CRLF +
            'Content-Type: ' + mimeType + CRLF;

        // Pad preamble to a 3-byte boundary so its base64 has no trailing '='.
        // After appending 'X-Pad: {padStr}\r\n\r\n' (11 + padLen chars total),
        // the full preamble length must be divisible by 3.
        Integer padLen = Math.mod(3 - Math.mod(preamble.length() + 11, 3), 3);
        String padStr = '';
        for (Integer i = 0; i < padLen; i++) padStr += 'a';
        preamble += 'X-Pad: ' + padStr + CRLF + CRLF;
        // preamble.length() % 3 == 0 guaranteed

        String endStr  = CRLF + '--' + boundary + '--' + CRLF;
        String cleanFile = base64File.replaceAll('\\s', '');

        // Determine how many '=' chars pad the file base64 → tells us file byte alignment
        // numPad=0 → r=0, numPad=1 → r=2, numPad=2 → r=1   (r = fileByteCount % 3)
        Integer numPad = cleanFile.endsWith('==') ? 2 : (cleanFile.endsWith('=') ? 1 : 0);
        Integer r      = (numPad == 0) ? 0 : (numPad == 1 ? 2 : 1);

        String b64Preamble = EncodingUtil.base64Encode(Blob.valueOf(preamble));
        // No '=' in b64Preamble since preamble.length() % 3 == 0

        String finalB64;
        if (r == 0) {
            // File bytes are 3-byte aligned: safe to concatenate directly
            finalB64 = b64Preamble
                     + cleanFile
                     + EncodingUtil.base64Encode(Blob.valueOf(endStr));
        } else {
            // File bytes are NOT aligned: bridge last partial group with leading bytes of endStr
            Integer borrowCount  = 3 - r; // bytes to absorb from endStr (1 or 2)

            String lastGroup     = cleanFile.substring(cleanFile.length() - 4); // e.g. 'XY==' or 'XYZ='
            String fileNoLast    = cleanFile.substring(0, cleanFile.length() - 4);

            Blob lastBlob    = EncodingUtil.base64Decode(lastGroup);          // r bytes
            Blob borrowedBlob = Blob.valueOf(endStr.substring(0, borrowCount)); // borrowCount bytes
            String restEnd   = endStr.substring(borrowCount);

            // Merge r + borrowCount = 3 bytes via hex to avoid Apex's lack of Blob concat
            Blob bridge    = concatBlobs(lastBlob, borrowedBlob);
            String b64Bridge = EncodingUtil.base64Encode(bridge); // 4 chars, no '='

            finalB64 = b64Preamble
                     + fileNoLast
                     + b64Bridge
                     + EncodingUtil.base64Encode(Blob.valueOf(restEnd));
        }

        return EncodingUtil.base64Decode(finalB64);
    }

    // Concatenate two Blobs via hex strings (Apex has no native Blob.concat())
    private static Blob concatBlobs(Blob a, Blob b) {
        return EncodingUtil.convertFromHex(
            EncodingUtil.convertToHex(a) + EncodingUtil.convertToHex(b)
        );
    }

    // ---------------------------------------------------------------------------
    // Private: build template components list
    // ---------------------------------------------------------------------------

    private static List<Object> buildComponents(WhatsAppRequest request, String mediaId) {
        List<Object> components = new List<Object>();

        List<Object> bodyParams = new List<Object>{
            new Map<String, Object>{
                'type'           => 'text',
                'text'           => String.isBlank(request.userName) ? 'there' : request.userName,
                'parameter_name' => 'user_name'
            }
        };

        if (request.templateName == TEMPLATE_LEAD) {
            bodyParams.add(new Map<String, Object>{
                'type'           => 'text',
                'text'           => String.isBlank(request.serviceName) ? 'one of our products.' : request.serviceName,
                'parameter_name' => 'service_name'
            });
        }

        if (request.templateName == TEMPLATE_INVOICE) {
            bodyParams.add(new Map<String, Object>{
                'type'           => 'text',
                'text'           => String.isBlank(request.pdfFileName) ? '' : request.pdfFileName,
                'parameter_name' => 'invoice_name'
            });
        }

        components.add(new Map<String, Object>{
            'type'       => 'body',
            'parameters' => bodyParams
        });

        // Header with document — uses media_id (uploaded) or link (public URL)
        Boolean hasDocument = !String.isBlank(mediaId) || !String.isBlank(request.pdfUrl);
        if (hasDocument) {
            Map<String, Object> docMap = new Map<String, Object>{
                'filename' => String.isBlank(request.pdfFileName) ? 'document.pdf' : request.pdfFileName
            };
            if (!String.isBlank(mediaId)) {
                docMap.put('id', mediaId);       // uploaded via Media API
            } else {
                docMap.put('link', request.pdfUrl); // public URL
            }

            components.add(new Map<String, Object>{
                'type'       => 'header',
                'parameters' => new List<Object>{
                    new Map<String, Object>{
                        'type'     => 'document',
                        'document' => docMap
                    }
                }
            });
        }

        return components;
    }

    private static WhatsAppResponse errorResponse(String message) {
        WhatsAppResponse resp = new WhatsAppResponse();
        resp.success      = false;
        resp.errorMessage = message;
        return resp;
    }

    // ---------------------------------------------------------------------------
    // Example usage (can be called from Apex triggers, flows, or other classes)
    // ---------------------------------------------------------------------------
    /*
        // Send a quote template with a PDF attachment
        WhatsAppService.WhatsAppRequest req = new WhatsAppService.WhatsAppRequest();
        req.toPhone       = '919876543210';
        req.templateName  = 'products_quote_template_v1';
        req.userName      = 'John';
        req.pdfUrl        = 'https://example.com/quote.pdf';
        req.pdfFileName   = 'quote.pdf';

        WhatsAppService.WhatsAppResponse res = WhatsAppService.sendTemplateMessage(req);
        System.debug(res.success ? res.responseBody : res.errorMessage);

        // Send a lead creation template
        WhatsAppService.WhatsAppRequest leadReq = new WhatsAppService.WhatsAppRequest();
        leadReq.toPhone      = '919876543210';
        leadReq.templateName = 'new_lead_creation_template_message_v1';
        leadReq.userName     = 'Jane';
        leadReq.serviceName  = 'Cloud Consulting';

        WhatsAppService.WhatsAppResponse leadRes = WhatsAppService.sendTemplateMessage(leadReq);
        System.debug(leadRes.success ? leadRes.responseBody : leadRes.errorMessage);
    */
}