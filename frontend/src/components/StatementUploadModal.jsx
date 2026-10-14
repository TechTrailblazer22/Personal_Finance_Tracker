import React, { useState, useRef } from 'react';
import {
  UploadCloud,
  FileText,
  CheckCircle2,
  AlertCircle,
  X,
  Download,
  Building2,
  Sparkles,
  ArrowRight,
  RefreshCw,
  FileSpreadsheet,
} from 'lucide-react';
import { api } from '../api';

const BANK_PRESETS = [
  { id: 'auto', label: 'Auto-Detect Bank Format', desc: 'Auto-detect columns and headers' },
  { id: 'hdfc', label: 'HDFC Bank', desc: 'Savings / Current Account statement' },
  { id: 'sbi', label: 'State Bank of India (SBI)', desc: 'Personal Banking statement' },
  { id: 'icici', label: 'ICICI Bank', desc: 'Savings / Credit Card statement' },
  { id: 'axis', label: 'Axis Bank', desc: 'Retail banking statement' },
  { id: 'generic', label: 'Generic / Standard CSV', desc: 'Standard Date, Narration, Amount format' },
];

export default function StatementUploadModal({ isOpen, onClose, onImportSuccess }) {
  const [file, setFile] = useState(null);
  const [bankPreset, setBankPreset] = useState('auto');
  const [isDragging, setIsDragging] = useState(false);
  const [isUploading, setIsUploading] = useState(false);
  const [errorMsg, setErrorMsg] = useState('');
  const [resultData, setResultData] = useState(null);
  const fileInputRef = useRef(null);

  if (!isOpen) return null;

  const handleDragOver = (e) => {
    e.preventDefault();
    setIsDragging(true);
  };

  const handleDragLeave = () => {
    setIsDragging(false);
  };

  const handleDrop = (e) => {
    e.preventDefault();
    setIsDragging(false);
    if (e.dataTransfer.files && e.dataTransfer.files[0]) {
      validateAndSetFile(e.dataTransfer.files[0]);
    }
  };

  const handleFileSelect = (e) => {
    if (e.target.files && e.target.files[0]) {
      validateAndSetFile(e.target.files[0]);
    }
  };

  const validateAndSetFile = (selectedFile) => {
    setErrorMsg('');
    const ext = selectedFile.name.toLowerCase();
    if (!ext.endsWith('.csv') && !ext.endsWith('.pdf') && !ext.endsWith('.txt')) {
      setErrorMsg('Please select a valid CSV (.csv) or PDF (.pdf) bank statement file.');
      return;
    }
    if (selectedFile.size > 20 * 1024 * 1024) {
      setErrorMsg('File size exceeds the 20MB limit.');
      return;
    }
    setFile(selectedFile);
  };

  const handleUpload = async () => {
    if (!file) return;
    try {
      setIsUploading(true);
      setErrorMsg('');

      const formData = new FormData();
      formData.append('file', file);
      formData.append('bank_preset', bankPreset);

      const res = await api.uploadStatement(formData);
      setResultData(res);
      onImportSuccess?.(res);
    } catch (err) {
      setErrorMsg(err.message || 'Failed to process statement. Please check file format.');
    } finally {
      setIsUploading(false);
    }
  };

  const handleReset = () => {
    setFile(null);
    setResultData(null);
    setErrorMsg('');
    if (fileInputRef.current) fileInputRef.current.value = '';
  };

  const formatFileSize = (bytes) => {
    if (!bytes) return '0 B';
    const k = 1024;
    const sizes = ['B', 'KB', 'MB'];
    const i = Math.floor(Math.log(bytes) / Math.log(k));
    return parseFloat((bytes / Math.pow(k, i)).toFixed(1)) + ' ' + sizes[i];
  };

  return (
    <div className="auth-modal-overlay" onClick={onClose}>
      <div className="statement-modal-content" onClick={(e) => e.stopPropagation()}>
        {/* Header */}
        <div className="auth-modal-header">
          <div style={{ display: 'flex', alignItems: 'center', gap: '10px' }}>
            <div className="statement-modal-icon-badge">
              <UploadCloud size={20} />
            </div>
            <div>
              <h3 style={{ margin: 0, fontSize: '1.15rem', color: '#f8fafc' }}>
                Import Bank Statement
              </h3>
              <p style={{ margin: 0, fontSize: '0.78rem', color: '#94a3b8' }}>
                Upload HDFC, SBI, ICICI, Axis or generic CSV / PDF statements
              </p>
            </div>
          </div>
          <button className="modal-close-x" onClick={onClose}>
            <X size={18} />
          </button>
        </div>

        {/* Modal Body */}
        <div className="statement-modal-body">
          {resultData ? (
            /* Results View */
            <div className="statement-result-card">
              <div className="statement-result-header">
                <CheckCircle2 size={36} style={{ color: '#34d399' }} />
                <h4>Statement Successfully Ingested!</h4>
                <p>{resultData.message}</p>
              </div>

              <div className="statement-stats-grid">
                <div className="statement-stat-box">
                  <span className="stat-label">Total Extracted</span>
                  <span className="stat-value">{resultData.total_parsed}</span>
                </div>
                <div className="statement-stat-box highlight-green">
                  <span className="stat-label">New Transactions</span>
                  <span className="stat-value">{resultData.imported_count}</span>
                </div>
                <div className="statement-stat-box highlight-purple">
                  <span className="stat-label">Duplicates Skipped</span>
                  <span className="stat-value">{resultData.duplicate_count}</span>
                </div>
              </div>

              {resultData.items && resultData.items.length > 0 && (
                <div className="statement-preview-list">
                  <div className="preview-list-title">Sample Ingested Rows:</div>
                  <div className="preview-items-scroll">
                    {resultData.items.slice(0, 5).map((item, idx) => (
                      <div key={idx} className="preview-item-row">
                        <span className="preview-item-date">{item.display_date}</span>
                        <span className="preview-item-merchant">{item.merchant}</span>
                        <span className="preview-item-category">[{item.category}]</span>
                        <span className={`preview-item-amount ${item.type === 'credit' ? 'credit' : 'debit'}`}>
                          {item.type === 'credit' ? '+' : '-'}₹{Number(item.amount).toLocaleString('en-IN', { minimumFractionDigits: 2 })}
                        </span>
                      </div>
                    ))}
                  </div>
                </div>
              )}

              <div style={{ display: 'flex', gap: '10px', marginTop: '20px' }}>
                <button
                  type="button"
                  className="btn btn-secondary"
                  onClick={handleReset}
                  style={{ flex: 1, justifyContent: 'center' }}
                >
                  <RefreshCw size={15} /> Upload Another
                </button>
                <button
                  type="button"
                  className="btn btn-primary"
                  onClick={onClose}
                  style={{ flex: 1, justifyContent: 'center' }}
                >
                  Done & View Ledger <ArrowRight size={15} />
                </button>
              </div>
            </div>
          ) : (
            /* Upload Form View */
            <>
              {errorMsg && (
                <div className="statement-error-banner">
                  <AlertCircle size={16} />
                  <span>{errorMsg}</span>
                </div>
              )}

              {/* Bank Preset Selector */}
              <div className="statement-form-group">
                <label className="statement-form-label">
                  <Building2 size={15} /> Select Bank Format
                </label>
                <select
                  className="form-select statement-select"
                  value={bankPreset}
                  onChange={(e) => setBankPreset(e.target.value)}
                  disabled={isUploading}
                >
                  {BANK_PRESETS.map((b) => (
                    <option key={b.id} value={b.id}>
                      {b.label} — {b.desc}
                    </option>
                  ))}
                </select>
              </div>

              {/* Drag and Drop Zone */}
              <div
                className={`statement-dropzone ${isDragging ? 'dragging' : ''} ${file ? 'has-file' : ''}`}
                onDragOver={handleDragOver}
                onDragLeave={handleDragLeave}
                onDrop={handleDrop}
                onClick={() => !file && fileInputRef.current?.click()}
              >
                <input
                  type="file"
                  ref={fileInputRef}
                  style={{ display: 'none' }}
                  accept=".csv,.pdf,.txt"
                  onChange={handleFileSelect}
                  disabled={isUploading}
                />

                {file ? (
                  <div className="file-selected-card">
                    <div className="file-info-icon">
                      {file.name.endsWith('.pdf') ? (
                        <FileText size={28} style={{ color: '#f43f5e' }} />
                      ) : (
                        <FileSpreadsheet size={28} style={{ color: '#10b981' }} />
                      )}
                    </div>
                    <div className="file-details">
                      <div className="file-name">{file.name}</div>
                      <div className="file-size">{formatFileSize(file.size)}</div>
                    </div>
                    <button
                      type="button"
                      className="file-remove-btn"
                      onClick={(e) => {
                        e.stopPropagation();
                        setFile(null);
                      }}
                      title="Remove file"
                    >
                      <X size={16} />
                    </button>
                  </div>
                ) : (
                  <div className="dropzone-empty-content">
                    <div className="dropzone-icon-circle">
                      <UploadCloud size={32} />
                    </div>
                    <div className="dropzone-prompt">
                      <span>Click to upload</span> or drag & drop bank statement
                    </div>
                    <div className="dropzone-hint">
                      Supported formats: <strong>CSV</strong> (.csv), <strong>PDF</strong> (.pdf), <strong>Text</strong> (.txt) up to 20MB
                    </div>
                  </div>
                )}
              </div>

              {/* Sample Template & Help Bar */}
              <div className="statement-template-helper">
                <a
                  href={api.getStatementTemplateUrl()}
                  download="nexus_statement_sample_template.csv"
                  className="template-download-link"
                >
                  <Download size={14} /> Download Sample CSV Template
                </a>
                <span className="template-helper-text">
                  <Sparkles size={13} style={{ color: '#818cf8' }} /> Auto-categorized via rule engine
                </span>
              </div>
            </>
          )}
        </div>

        {/* Modal Footer */}
        {!resultData && (
          <div className="auth-modal-footer">
            <button
              type="button"
              className="btn btn-secondary"
              onClick={onClose}
              disabled={isUploading}
            >
              Cancel
            </button>
            <button
              type="button"
              className="btn btn-primary"
              disabled={!file || isUploading}
              onClick={handleUpload}
              style={{ minWidth: '150px', justifyContent: 'center' }}
            >
              {isUploading ? (
                <>
                  <RefreshCw size={15} className="spin-animate" />
                  <span>Processing...</span>
                </>
              ) : (
                <>
                  <UploadCloud size={15} />
                  <span>Import Statement</span>
                </>
              )}
            </button>
          </div>
        )}
      </div>
    </div>
  );
}
