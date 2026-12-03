/**
 * ――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――
 * Class Name      : VoiceRecorderController
 * Author          : <YourName>
 * Created Date    : Oct 14, 2026
 * Last Modified By: <YourName>
 * Last Modified On: Oct 14, 2026
 * Description     : This class implements for......
 *  
 * Change History  :
 *  Date          │   Author     │   Change
 * ――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――
 *  Oct 14, 2026  │ <YourName>   │ Initial version
 * ――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――
 */

public with sharing class VoiceRecorderController {

    public class VoiceRecordingInfo {
        @AuraEnabled public String id;
        @AuraEnabled public String title;
        @AuraEnabled public String createdDate;
        @AuraEnabled public String downloadUrl;
    }

    @AuraEnabled(cacheable=true)
    public static List<VoiceRecordingInfo> getVoiceRecordings(Id recordId) {
        List<VoiceRecordingInfo> results = new List<VoiceRecordingInfo>();

        List<ContentDocumentLink> links = [
            SELECT ContentDocumentId
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :recordId
        ];
        if (links.isEmpty()) return results;

        Set<Id> docIds = new Set<Id>();
        for (ContentDocumentLink link : links) docIds.add(link.ContentDocumentId);

        List<ContentVersion> versions = [
            SELECT Id, Title, CreatedDate
            FROM ContentVersion
            WHERE ContentDocumentId IN :docIds
              AND IsLatest = true
              AND Title LIKE 'Voice-Note-%'
            ORDER BY CreatedDate DESC
        ];

        String tz = UserInfo.getTimeZone().getID();
        for (ContentVersion cv : versions) {
            VoiceRecordingInfo info = new VoiceRecordingInfo();
            info.id          = cv.Id;
            info.title       = cv.Title;
            info.createdDate = cv.CreatedDate.format('dd MMM yyyy, hh:mm a', tz);
            info.downloadUrl = '/sfc/servlet.shepherd/version/download/' + cv.Id;
            results.add(info);
        }
        return results;
    }

    @AuraEnabled
    public static String saveVoiceRecording(String recordId, String base64Data, String taskSubject) {
        if (String.isBlank(taskSubject)) {
            throw new AuraHandledException('Task Subject is required.');
        }

        try {
            // 1. Create Task record attached to Lead/Parent Record
            Task newTask = new Task(
                WhoId = recordId.startsWith('00Q') ? recordId : null,
                WhatId = !recordId.startsWith('00Q') ? recordId : null,
                Subject = taskSubject,
                Status = 'Completed',
                ActivityDate = Date.today(),
                Description = 'Voice recording captured via Voice Recorder LWC.'
            );
            insert newTask;

            // 2. Create ContentVersion with title as the Task Subject
            Blob fileBody = EncodingUtil.base64Decode(base64Data);
            ContentVersion cv = new ContentVersion(
                Title = taskSubject,
                PathOnClient = taskSubject.replaceAll('[^a-zA-Z0-9]', '_') + '.wav',
                VersionData = fileBody,
                IsMajorVersion = true
            );
            insert cv;

            // Retrieve ContentDocumentId
            ContentVersion insertedCv = [SELECT Id, ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id LIMIT 1];

            // 3. Attach file to CURRENT record (Lead / parent page)
            ContentDocumentLink cdlCurrentRecord = new ContentDocumentLink(
                ContentDocumentId = insertedCv.ContentDocumentId,
                LinkedEntityId = recordId,
                ShareType = 'V',
                Visibility = 'AllUsers'
            );

            // 4. Also attach file to Task record
            ContentDocumentLink cdlTask = new ContentDocumentLink(
                ContentDocumentId = insertedCv.ContentDocumentId,
                LinkedEntityId = newTask.Id,
                ShareType = 'V',
                Visibility = 'AllUsers'
            );

            insert new List<ContentDocumentLink>{ cdlCurrentRecord, cdlTask };

            return newTask.Id;
        } catch (Exception e) {
            throw new AuraHandledException('Error saving recording: ' + e.getMessage());
        }
    }

    @AuraEnabled(cacheable=true)
    public static String getTaskAudioUrl(String taskId) {
        try {
            List<ContentDocumentLink> links = [
                SELECT ContentDocumentId 
                FROM ContentDocumentLink 
                WHERE LinkedEntityId = :taskId 
                LIMIT 1
            ];

            if (!links.isEmpty()) {
                ContentVersion cv = [
                    SELECT Id 
                    FROM ContentVersion 
                    WHERE ContentDocumentId = :links[0].ContentDocumentId 
                    AND IsLatest = true 
                    LIMIT 1
                ];
                return '/sfc/servlet.shepherd/version/download/' + cv.Id;
            }
            return null;
        } catch (Exception e) {
            throw new AuraHandledException('Error fetching audio file: ' + e.getMessage());
        }
    }
}