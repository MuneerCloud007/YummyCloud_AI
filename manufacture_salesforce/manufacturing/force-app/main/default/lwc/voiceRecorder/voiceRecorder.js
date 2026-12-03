import { LightningElement, api, track, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { RefreshEvent } from 'lightning/refresh';
import { refreshApex } from '@salesforce/apex';
import saveVoiceRecording from '@salesforce/apex/VoiceRecorderController.saveVoiceRecording';
import getTaskAudioUrl from '@salesforce/apex/VoiceRecorderController.getTaskAudioUrl';
import getVoiceRecordings from '@salesforce/apex/VoiceRecorderController.getVoiceRecordings';

export default class VoiceRecorder extends LightningElement {
    @api recordId;
    @api objectApiName;

    @track currentState = 'IDLE';
    @track timerSeconds = 0;
    @track audioUrl = null;
    @track taskAudioUrl = null;
    @track taskSubject = '';
    @track isSaving = false;
    @track voiceRecordings = [];

    mediaRecorder;
    audioChunks = [];
    timerInterval;
    audioBlob = null;
    _wiredRecordingsResult;

    get isTaskPage() {
        return this.objectApiName === 'Task';
    }

    @wire(getTaskAudioUrl, { taskId: '$recordId' })
    wiredTaskAudio({ error, data }) {
        if (data) {
            this.taskAudioUrl = data;
        } else if (error) {
            console.error('Error fetching task audio:', error);
        }
    }

    @wire(getVoiceRecordings, { recordId: '$recordId' })
    wiredRecordings(result) {
        this._wiredRecordingsResult = result;
        if (result.data) {
            this.voiceRecordings = result.data;
        } else if (result.error) {
            console.error('Error fetching voice recordings:', result.error);
        }
    }

    get hasVoiceRecordings() { return this.voiceRecordings && this.voiceRecordings.length > 0; }
    get recordingCount()     { return this.voiceRecordings ? String(this.voiceRecordings.length) : '0'; }

    get isIdle() { return this.currentState === 'IDLE'; }
    get isRecording() { return this.currentState === 'RECORDING'; }
    get isPaused() { return this.currentState === 'PAUSED'; }
    get hasRecorded() { return this.currentState === 'STOPPED' && this.audioUrl; }

    get formattedTime() {
        const mins = Math.floor(this.timerSeconds / 60).toString().padStart(2, '0');
        const secs = (this.timerSeconds % 60).toString().padStart(2, '0');
        return `${mins}:${secs}`;
    }

    async startRecording() {
        try {
            const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
            this.mediaRecorder = new MediaRecorder(stream);
            this.audioChunks = [];

            this.mediaRecorder.ondataavailable = (event) => {
                if (event.data.size > 0) {
                    this.audioChunks.push(event.data);
                }
            };

            this.mediaRecorder.onstop = () => {
                this.audioBlob = new Blob(this.audioChunks, { type: 'audio/wav' });
                this.audioUrl = URL.createObjectURL(this.audioBlob);
            };

            this.mediaRecorder.start();
            this.currentState = 'RECORDING';
            this.timerSeconds = 0; // Reset timer only when starting a fresh recording session
            this.startTimer();
        } catch (error) {
            this.showToast('Microphone Error', 'Unable to access microphone.', 'error');
        }
    }

    pauseRecording() {
        if (this.mediaRecorder && this.mediaRecorder.state === 'recording') {
            this.mediaRecorder.pause();
            this.currentState = 'PAUSED';
            this.stopTimer();
        }
    }

    resumeRecording() {
        if (this.mediaRecorder && this.mediaRecorder.state === 'paused') {
            this.mediaRecorder.resume();
            this.currentState = 'RECORDING';
            this.startTimer(); // Resume timer from current this.timerSeconds value
        }
    }

    stopRecording() {
        if (this.mediaRecorder && this.mediaRecorder.state !== 'inactive') {
            this.mediaRecorder.stop();
            this.mediaRecorder.stream.getTracks().forEach(track => track.stop());
            this.currentState = 'STOPPED';
            this.stopTimer();
        }
    }

    async handleReRecord() {
        this.clearAudioSession();
        await this.startRecording();
    }

    resetRecording() {
        this.clearAudioSession();
        this.taskSubject = '';
        this.currentState = 'IDLE';
    }

    clearAudioSession() {
        if (this.mediaRecorder && this.mediaRecorder.stream) {
            this.mediaRecorder.stream.getTracks().forEach(track => track.stop());
        }
        this.stopTimer();
        this.timerSeconds = 0;
        this.audioUrl = null;
        this.audioBlob = null;
        this.audioChunks = [];
    }

    handleSubjectChange(event) {
        this.taskSubject = event.target.value;
    }

    getVoiceNoteName() {
        const today = new Date();

        const day = String(today.getDate()).padStart(2, '0');
        const month = today.toLocaleString('en-US', { month: 'short' });
        const year = today.getFullYear();

        return `Voice-Note-${day}-${month}-${year}`;
    }

    async handleSave() {
        /*
        const inputField = this.template.querySelector('.task-subject-input');
        if (inputField && !inputField.reportValidity()) {
            return;
        }
        */

        const subject = this.getVoiceNoteName();
        
        /*
        if (!this.taskSubject || !this.taskSubject.trim()) {
            this.showToast('Validation Error', 'Task Subject is required.', 'error');
            return;
        }
        */

        if (!this.audioBlob) return;

        this.isSaving = true;
        try {
            const base64Data = await this.convertBlobToBase64(this.audioBlob);

            await saveVoiceRecording({
                recordId: this.recordId,
                base64Data: base64Data,
                taskSubject: subject.trim()
            });

            this.showToast('Success', 'Voice recording and Task saved successfully!', 'success');
            this.resetRecording();
            this.dispatchEvent(new RefreshEvent());
            await refreshApex(this._wiredRecordingsResult);
        } catch (error) {
            this.showToast('Error', error.body ? error.body.message : error.message, 'error');
        } finally {
            this.isSaving = false;
        }
    }

    convertBlobToBase64(blob) {
        return new Promise((resolve, reject) => {
            const reader = new FileReader();
            reader.onloadend = () => {
                const base64String = reader.result.split(',')[1];
                resolve(base64String);
            };
            reader.onerror = reject;
            reader.readAsDataURL(blob);
        });
    }

    startTimer() {
        this.stopTimer();
        // Continue counting upwards from existing value of timerSeconds
        this.timerInterval = setInterval(() => {
            this.timerSeconds += 1;
        }, 1000);
    }

    stopTimer() {
        if (this.timerInterval) {
            clearInterval(this.timerInterval);
        }
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}