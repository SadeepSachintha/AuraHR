const { createClient } = require('@supabase/supabase-js');

const DEFAULT_DEV_ORIGINS = ['http://localhost:5173', 'http://127.0.0.1:5173'];

function getAllowedOrigins() {
  const configured = (process.env.ALLOWED_ORIGINS || '')
    .split(',')
    .map((origin) => origin.trim())
    .filter(Boolean);

  if (configured.length > 0) {
    return configured;
  }

  return process.env.NODE_ENV === 'production' ? [] : DEFAULT_DEV_ORIGINS;
}

function buildHeaders(requestOrigin) {
  const allowedOrigins = getAllowedOrigins();
  const baseHeaders = {
    'Access-Control-Allow-Headers': 'Content-Type, Authorization, X-Company-ID',
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
    'Content-Type': 'application/json',
    'Vary': 'Origin',
    'Cache-Control': 'no-store'
  };

  if (requestOrigin && allowedOrigins.includes(requestOrigin)) {
    baseHeaders['Access-Control-Allow-Origin'] = requestOrigin;
  }

  return baseHeaders;
}

function calculateDistance(lat1, lon1, lat2, lon2) {
  const R = 6371000;
  const dLat = (lat2 - lat1) * Math.PI / 180;
  const dLon = (lon2 - lon1) * Math.PI / 180;
  const a =
    Math.sin(dLat / 2) * Math.sin(dLat / 2) +
    Math.cos(lat1 * Math.PI / 180) * Math.cos(lat2 * Math.PI / 180) *
    Math.sin(dLon / 2) * Math.sin(dLon / 2);
  const c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
  return R * c;
}

function parseJsonBody(rawBody) {
  if (!rawBody) return null;
  try {
    const parsed = JSON.parse(rawBody);
    return parsed && typeof parsed === 'object' ? parsed : null;
  } catch {
    return null;
  }
}

function normalizeRole(role) {
  const normalized = String(role || '').toLowerCase().trim();
  if (normalized === 'super_admin' || normalized === 'super admin') return 'super_admin';
  if (normalized === 'hr_specialist' || normalized === 'hr specialist') return 'hr_specialist';
  if (normalized === 'department_manager' || normalized === 'department manager') return 'department_manager';
  if (normalized === 'employee') return 'employee';
  return 'hr_specialist';
}

function getClientIp(eventHeaders) {
  return (
    eventHeaders['x-nf-client-connection-ip'] ||
    (eventHeaders['x-forwarded-for'] ? eventHeaders['x-forwarded-for'].split(',')[0].trim() : '') ||
    'unknown'
  );
}

async function resolveAuthContext(supabase, authHeader, requestedCompanyId) {
  if (!authHeader || !authHeader.startsWith('Bearer ')) {
    return { error: 'Missing or invalid Authorization header', status: 401 };
  }

  const token = authHeader.slice(7).trim();
  if (!token) {
    return { error: 'Missing bearer token', status: 401 };
  }

  const { data: userData, error: authError } = await supabase.auth.getUser(token);
  if (authError || !userData?.user) {
    return { error: 'Invalid or expired authentication token', status: 401 };
  }

  const user = userData.user;
  const appMeta = user.app_metadata || {};

  let companyId = typeof appMeta.company_id === 'string' && appMeta.company_id ? appMeta.company_id : '';
  let role = typeof appMeta.role === 'string' && appMeta.role ? normalizeRole(appMeta.role) : '';
  let empId = typeof appMeta.emp_id === 'string' ? appMeta.emp_id : null;
  let dept = typeof appMeta.dept === 'string' ? appMeta.dept : null;

  const { data: membership } = await supabase
    .from('tenant_memberships')
    .select('company_id, role, emp_id, dept')
    .eq('user_id', user.id)
    .maybeSingle();

  if (membership) {
    companyId = membership.company_id || companyId;
    role = normalizeRole(membership.role || role);
    empId = membership.emp_id || empId;
    dept = membership.dept || dept;
  }

  if (!companyId) {
    return { error: 'User is not assigned to an authorized tenant', status: 403 };
  }

  if (requestedCompanyId && requestedCompanyId !== companyId) {
    return { error: 'Cross-tenant access denied', status: 403 };
  }

  return {
    user,
    companyId,
    role: role || 'hr_specialist',
    empId,
    dept
  };
}

exports.handler = async (event) => {
  const requestHeaders = event.headers || {};
  const origin = requestHeaders.origin || requestHeaders.Origin || '';
  const headers = buildHeaders(origin);

  if (event.httpMethod === 'OPTIONS') {
    return { statusCode: 204, headers };
  }

  const supabaseUrl = process.env.SUPABASE_URL;
  const supabaseServiceKey = process.env.SUPABASE_SERVICE_KEY;

  if (!supabaseUrl || !supabaseServiceKey) {
    return {
      statusCode: 500,
      headers,
      body: JSON.stringify({ error: 'Server configuration error.' })
    };
  }

  const supabase = createClient(supabaseUrl, supabaseServiceKey);

  const authHeader = requestHeaders.authorization || requestHeaders.Authorization || '';
  const requestedCompanyId = requestHeaders['x-company-id'] || requestHeaders['X-Company-ID'] || '';
  const auth = await resolveAuthContext(supabase, authHeader, requestedCompanyId);

  if (auth.error) {
    return {
      statusCode: auth.status,
      headers,
      body: JSON.stringify({ error: auth.error })
    };
  }

  const { user, companyId, role, empId, dept } = auth;
  const isAdmin = role === 'super_admin' || role === 'hr_specialist';
  const isManagerOrAdmin = isAdmin || role === 'department_manager';

  const path = event.path || '';
  let route = '';
  if (path.includes('/api/')) {
    route = path.substring(path.indexOf('/api/') + 5);
  } else if (path.includes('/functions/api/')) {
    route = path.substring(path.indexOf('/functions/api/') + 15);
  } else {
    route = path.split('/').pop() || '';
  }
  route = route.split('/')[0];

  const method = event.httpMethod;

  try {
    switch (route) {
      case 'employees':
        if (method === 'GET') {
          let query = supabase
            .from('employees')
            .select('*')
            .eq('company_id', companyId)
            .order('id', { ascending: true });

          if (role === 'employee' && empId) {
            query = query.eq('id', empId);
          } else if (role === 'department_manager') {
            query = query.eq('dept', dept || 'Engineering');
          }

          const { data, error } = await query;
          if (error) throw error;

          const sanitized = role === 'department_manager'
            ? (data || []).map((emp) => ({
                ...emp,
                salary: 0,
                allowance: 0,
                epf_no: 'MASKED'
              }))
            : data;

          return { statusCode: 200, headers, body: JSON.stringify(sanitized) };
        } else if (method === 'POST') {
          if (!isAdmin) {
            return { statusCode: 403, headers, body: JSON.stringify({ error: 'Forbidden: admin privileges required.' }) };
          }
          const bodyData = parseJsonBody(event.body);
          if (!bodyData) {
            return { statusCode: 400, headers, body: JSON.stringify({ error: 'Invalid JSON request body.' }) };
          }
          bodyData.company_id = companyId;

          const { error } = await supabase.from('employees').upsert(bodyData);
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify({ success: true }) };
        }
        break;

      case 'attendance':
        if (method === 'GET') {
          let query = supabase
            .from('attendance')
            .select('*')
            .eq('company_id', companyId)
            .order('id', { ascending: true });

          if (role === 'employee' && empId) {
            query = query.eq('emp_id', empId);
          }

          const { data, error } = await query;
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify(data) };
        } else if (method === 'POST') {
          const bodyData = parseJsonBody(event.body);
          if (!bodyData) {
            return { statusCode: 400, headers, body: JSON.stringify({ error: 'Invalid JSON request body.' }) };
          }

          if (role === 'employee' && empId && bodyData.emp_id !== empId) {
            return { statusCode: 403, headers, body: JSON.stringify({ error: 'Forbidden: cannot modify another employee attendance.' }) };
          }

          bodyData.company_id = companyId;

          const isClockIn = bodyData.clock_in && !bodyData.clock_out;
          if (isClockIn) {
            let lat = bodyData.latitude;
            let lng = bodyData.longitude;

            if ((!lat || !lng) && typeof bodyData.location === 'string') {
              const match = bodyData.location.match(/\((-?\d+\.\d+),\s*(-?\d+\.\d+)\)/);
              if (match) {
                lat = parseFloat(match[1]);
                lng = parseFloat(match[2]);
              }
            }

            if (lat && lng) {
              const { data: employee, error: empErr } = await supabase
                .from('employees')
                .select('home_office_lat, home_office_lng, geofence_radius_meters')
                .eq('id', bodyData.emp_id)
                .eq('company_id', companyId)
                .single();

              if (!empErr && employee && employee.home_office_lat && employee.home_office_lng) {
                const distance = calculateDistance(
                  parseFloat(lat),
                  parseFloat(lng),
                  parseFloat(employee.home_office_lat),
                  parseFloat(employee.home_office_lng)
                );
                const allowedRadius = employee.geofence_radius_meters || 200;

                if (distance > allowedRadius) {
                  return {
                    statusCode: 400,
                    headers,
                    body: JSON.stringify({
                      success: false,
                      error: `Geofence violation: You are ${Math.round(distance)}m away from the office. Required within ${allowedRadius}m.`
                    })
                  };
                }
              }
            }
          }

          let error;
          if (bodyData.id) {
            const { error: err } = await supabase
              .from('attendance')
              .update(bodyData)
              .eq('id', bodyData.id)
              .eq('company_id', companyId);
            error = err;
          } else {
            const { error: err } = await supabase
              .from('attendance')
              .insert([bodyData]);
            error = err;
          }
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify({ success: true }) };
        }
        break;

      case 'devices':
        if (method === 'GET') {
          let query = supabase
            .from('mobile_devices')
            .select('*')
            .eq('company_id', companyId)
            .order('id', { ascending: true });

          if (!isAdmin && empId) {
            query = query.eq('emp_id', empId);
          } else if (!isAdmin) {
            return { statusCode: 403, headers, body: JSON.stringify({ error: 'Forbidden.' }) };
          }

          const { data, error } = await query;
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify(data) };
        } else if (method === 'POST') {
          const bodyData = parseJsonBody(event.body);
          if (!bodyData) {
            return { statusCode: 400, headers, body: JSON.stringify({ error: 'Invalid JSON request body.' }) };
          }
          if (!isAdmin && empId && bodyData.emp_id !== empId) {
            return { statusCode: 403, headers, body: JSON.stringify({ error: 'Forbidden: cannot register device for another user.' }) };
          }
          bodyData.company_id = companyId;
          const { error } = await supabase
            .from('mobile_devices')
            .upsert(bodyData, { onConflict: 'device_token' });
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify({ success: true }) };
        }
        break;

      case 'leaves':
        if (method === 'GET') {
          let query = supabase
            .from('leaves')
            .select('*')
            .eq('company_id', companyId)
            .order('created_at', { ascending: true });

          if (role === 'employee' && empId) {
            query = query.eq('emp_id', empId);
          }

          const { data, error } = await query;
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify(data) };
        } else if (method === 'POST') {
          const bodyData = parseJsonBody(event.body);
          if (!bodyData) {
            return { statusCode: 400, headers, body: JSON.stringify({ error: 'Invalid JSON request body.' }) };
          }

          if (!isManagerOrAdmin) {
            if (!empId || bodyData.emp_id !== empId) {
              return { statusCode: 403, headers, body: JSON.stringify({ error: 'Forbidden.' }) };
            }
            bodyData.status = 'Pending';
          }

          bodyData.company_id = companyId;
          const { error } = await supabase.from('leaves').upsert(bodyData);
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify({ success: true }) };
        }
        break;

      case 'claims':
        if (method === 'GET') {
          let query = supabase
            .from('claims')
            .select('*')
            .eq('company_id', companyId)
            .order('created_at', { ascending: true });

          if (role === 'employee' && empId) {
            query = query.eq('emp_id', empId);
          }

          const { data, error } = await query;
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify(data) };
        } else if (method === 'POST') {
          const bodyData = parseJsonBody(event.body);
          if (!bodyData) {
            return { statusCode: 400, headers, body: JSON.stringify({ error: 'Invalid JSON request body.' }) };
          }

          if (!isManagerOrAdmin) {
            if (!empId || bodyData.emp_id !== empId) {
              return { statusCode: 403, headers, body: JSON.stringify({ error: 'Forbidden.' }) };
            }
            bodyData.status = 'Pending';
          }

          bodyData.company_id = companyId;
          const { error } = await supabase.from('claims').upsert(bodyData);
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify({ success: true }) };
        }
        break;

      case 'payslips':
        if (method === 'GET') {
          let query = supabase
            .from('payslips')
            .select('*')
            .eq('company_id', companyId)
            .order('created_at', { ascending: true });

          if (!isAdmin) {
            if (!empId) {
              return { statusCode: 403, headers, body: JSON.stringify({ error: 'Forbidden.' }) };
            }
            query = query.eq('emp_id', empId);
          }

          const { data, error } = await query;
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify(data) };
        } else if (method === 'POST') {
          if (!isAdmin) {
            return { statusCode: 403, headers, body: JSON.stringify({ error: 'Forbidden: admin privileges required.' }) };
          }
          const bodyData = parseJsonBody(event.body);
          if (!bodyData) {
            return { statusCode: 400, headers, body: JSON.stringify({ error: 'Invalid JSON request body.' }) };
          }
          bodyData.company_id = companyId;

          await supabase
            .from('payslips')
            .delete()
            .eq('company_id', companyId)
            .eq('emp_id', bodyData.emp_id)
            .eq('month', bodyData.month);

          const { error } = await supabase.from('payslips').insert([bodyData]);
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify({ success: true }) };
        }
        break;

      case 'projects':
        if (method === 'GET') {
          const { data, error } = await supabase
            .from('projects')
            .select('*')
            .eq('company_id', companyId)
            .order('id', { ascending: true });
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify(data) };
        } else if (method === 'POST') {
          if (!isManagerOrAdmin) {
            return { statusCode: 403, headers, body: JSON.stringify({ error: 'Forbidden.' }) };
          }
          const bodyData = parseJsonBody(event.body);
          if (!bodyData) {
            return { statusCode: 400, headers, body: JSON.stringify({ error: 'Invalid JSON request body.' }) };
          }
          bodyData.company_id = companyId;
          const { error } = await supabase.from('projects').upsert(bodyData);
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify({ success: true }) };
        }
        break;

      case 'tasks':
        if (method === 'GET') {
          const queryParams = event.queryStringParameters || {};
          let empFilter = queryParams.emp_id || '';
          if (empFilter.startsWith('eq.')) {
            empFilter = empFilter.substring(3);
          }

          let query = supabase
            .from('tasks')
            .select('*')
            .eq('company_id', companyId);

          if (role === 'employee' && empId) {
            query = query.eq('emp_id', empId);
          } else if (empFilter && /^[A-Za-z0-9_-]{1,64}$/.test(empFilter)) {
            query = query.eq('emp_id', empFilter);
          }

          const { data, error } = await query.order('id', { ascending: true });
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify(data) };
        } else if (method === 'POST') {
          const bodyData = parseJsonBody(event.body);
          if (!bodyData) {
            return { statusCode: 400, headers, body: JSON.stringify({ error: 'Invalid JSON request body.' }) };
          }
          if (!isManagerOrAdmin && (!empId || bodyData.emp_id !== empId)) {
            return { statusCode: 403, headers, body: JSON.stringify({ error: 'Forbidden.' }) };
          }
          bodyData.company_id = companyId;
          const { error } = await supabase.from('tasks').upsert(bodyData);
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify({ success: true }) };
        }
        break;

      case 'kpis':
        if (method === 'GET') {
          let query = supabase
            .from('kpis')
            .select('*')
            .eq('company_id', companyId);

          if (!isAdmin && empId) {
            query = query.eq('emp_id', empId);
          }

          const { data, error } = await query;
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify(data) };
        } else if (method === 'POST') {
          if (!isAdmin) {
            return { statusCode: 403, headers, body: JSON.stringify({ error: 'Forbidden: admin privileges required.' }) };
          }
          const bodyData = parseJsonBody(event.body);
          if (!bodyData) {
            return { statusCode: 400, headers, body: JSON.stringify({ error: 'Invalid JSON request body.' }) };
          }
          bodyData.company_id = companyId;
          const { error } = await supabase.from('kpis').upsert(bodyData);
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify({ success: true }) };
        }
        break;

      case 'audit_logs':
        if (method === 'GET') {
          if (role !== 'super_admin') {
            return { statusCode: 403, headers, body: JSON.stringify({ error: 'Forbidden: Super Admin required.' }) };
          }
          const { data, error } = await supabase
            .from('audit_logs')
            .select('*')
            .eq('company_id', companyId)
            .order('timestamp', { ascending: false })
            .limit(500);
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify(data) };
        } else if (method === 'POST') {
          const bodyData = parseJsonBody(event.body);
          if (!bodyData) {
            return { statusCode: 400, headers, body: JSON.stringify({ error: 'Invalid JSON request body.' }) };
          }
          const sanitizedLog = {
            timestamp: new Date().toISOString(),
            operator: user.email || 'authenticated-user',
            action_type: String(bodyData.action_type || 'System').slice(0, 64),
            details: String(bodyData.details || '').slice(0, 2000),
            ip_address: getClientIp(requestHeaders),
            company_id: companyId
          };
          const { error } = await supabase.from('audit_logs').insert([sanitizedLog]);
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify({ success: true }) };
        }
        break;

      case 'rosters':
        if (method === 'GET') {
          const { data, error } = await supabase
            .from('rosters')
            .select('*')
            .eq('company_id', companyId)
            .order('date', { ascending: true });
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify(data) };
        } else if (method === 'POST') {
          if (!isManagerOrAdmin) {
            return { statusCode: 403, headers, body: JSON.stringify({ error: 'Forbidden.' }) };
          }
          const bodyData = parseJsonBody(event.body);
          if (!bodyData) {
            return { statusCode: 400, headers, body: JSON.stringify({ error: 'Invalid JSON request body.' }) };
          }
          bodyData.company_id = companyId;
          const { error } = await supabase.from('rosters').upsert(bodyData);
          if (error) throw error;
          return { statusCode: 200, headers, body: JSON.stringify({ success: true }) };
        }
        break;

      case 'reset':
        if (method === 'POST') {
          if (role !== 'super_admin' || process.env.ALLOW_DEMO_RESET !== 'true') {
            return {
              statusCode: 403,
              headers,
              body: JSON.stringify({ error: 'Demo reset is disabled in this environment.' })
            };
          }

          await supabase.from('tasks').delete().eq('company_id', companyId);
          await supabase.from('projects').delete().eq('company_id', companyId);
          await supabase.from('kpis').delete().eq('company_id', companyId);
          await supabase.from('payslips').delete().eq('company_id', companyId);
          await supabase.from('claims').delete().eq('company_id', companyId);
          await supabase.from('leaves').delete().eq('company_id', companyId);
          await supabase.from('attendance').delete().eq('company_id', companyId);
          await supabase.from('employees').delete().eq('company_id', companyId);

          const defaultEmployees = [
            { id: 'EMP001', name: 'Kasun Silva', email: 'kasun.s@aurahr.io', role: 'Senior Software Engineer', dept: 'Engineering', salary: 135000, allowance: 25000, phone: '+94 77 123 4567', epf_no: 'EPF/2349/E01', avatar: 'https://images.unsplash.com/photo-1507003211169-0a1dd7228f2d?auto=format&fit=crop&q=80&w=100&h=100', status: 'online', company_id: companyId },
            { id: 'EMP002', name: 'Dilini Fernando', email: 'dilini.f@aurahr.io', role: 'Lead UI/UX Designer', dept: 'Product', salary: 120000, allowance: 15000, phone: '+94 77 987 6543', epf_no: 'EPF/2349/E02', avatar: 'https://images.unsplash.com/photo-1534528741775-53994a69daeb?auto=format&fit=crop&q=80&w=100&h=100', status: 'online', company_id: companyId },
            { id: 'EMP003', name: 'Fathima Rizna', email: 'rizna.f@aurahr.io', role: 'HR Operations Manager', dept: 'Human Resources', salary: 110000, allowance: 10000, phone: '+94 71 555 4321', epf_no: 'EPF/2349/HR01', avatar: 'https://images.unsplash.com/photo-1567532939604-b6b5b0db2604?auto=format&fit=crop&q=80&w=100&h=100', status: 'offline', company_id: companyId },
            { id: 'EMP004', name: 'Roshan Perera', email: 'roshan.p@aurahr.io', role: 'Marketing Specialist', dept: 'Marketing', salary: 85000, allowance: 8000, phone: '+94 72 333 4444', epf_no: 'EPF/2349/M04', avatar: 'https://images.unsplash.com/photo-1500648767791-00dcc994a43e?auto=format&fit=crop&q=80&w=100&h=100', status: 'offline', company_id: companyId },
            { id: 'EMP005', name: 'Sajith de Silva', email: 'sajith.d@aurahr.io', role: 'Senior Accountant', dept: 'Finance', salary: 105000, allowance: 12000, phone: '+94 77 444 8888', epf_no: 'EPF/2349/F05', avatar: 'https://images.unsplash.com/photo-1472099645785-5658abf4ff4e?auto=format&fit=crop&q=80&w=100&h=100', status: 'online', company_id: companyId }
          ];
          await supabase.from('employees').insert(defaultEmployees);

          const defaultProjects = [
            { id: 'P-1', name: 'Aura Web Portal v2.0', status: 'Active', deadline: '2026-08-15', progress: 68, company_id: companyId },
            { id: 'P-2', name: 'Mobile Biometric Engine', status: 'Active', deadline: '2026-07-20', progress: 45, company_id: companyId },
            { id: 'P-3', name: 'Compliance & Payroll Audit', status: 'Completed', deadline: '2026-06-30', progress: 100, company_id: companyId }
          ];
          await supabase.from('projects').insert(defaultProjects);

          const defaultTasks = [
            { id: 'T-1', project_id: 'P-1', emp_id: 'EMP001', title: 'Migrate Portal to React & Tailwind CSS', status: 'in-progress', due_date: '2026-07-05', company_id: companyId },
            { id: 'T-2', project_id: 'P-1', emp_id: 'EMP002', title: 'Implement Glassmorphism Dark Mode Styling', status: 'completed', due_date: '2026-06-28', company_id: companyId },
            { id: 'T-3', project_id: 'P-3', emp_id: 'EMP005', title: 'Verify Sri Lankan EPF/ETF compliance math', status: 'todo', due_date: '2026-07-10', company_id: companyId },
            { id: 'T-4', project_id: 'P-2', emp_id: 'EMP001', title: 'Resolve GPS accuracy & geofence validation lag', status: 'in-progress', due_date: '2026-06-25', company_id: companyId }
          ];
          await supabase.from('tasks').insert(defaultTasks);

          const defaultKpis = [
            { emp_id: 'EMP001', title: 'Complete Core HR Web modules', completion: 85, score: 4.5, feedback: 'Excellent progress in mobile interface integrations.', company_id: companyId },
            { emp_id: 'EMP002', title: 'Redesign employee self service views', completion: 100, score: 4.8, feedback: 'Stunning layout revisions; users love the glassmorphism approach.', company_id: companyId },
            { emp_id: 'EMP003', title: 'Update legal policy manuals', completion: 60, score: 3.9, feedback: 'Good drafts, requires finishing compliance chapters.', company_id: companyId },
            { emp_id: 'EMP004', title: 'Launch marketing campaign', completion: 40, score: 3.5, feedback: 'Need higher engagement on social channels.', company_id: companyId },
            { emp_id: 'EMP005', title: 'Complete auditing sheets', completion: 90, score: 4.2, feedback: 'Very meticulous financial calculation logs.', company_id: companyId }
          ];
          await supabase.from('kpis').insert(defaultKpis);

          return { statusCode: 200, headers, body: JSON.stringify({ success: true }) };
        }
        break;

      default:
        return {
          statusCode: 404,
          headers,
          body: JSON.stringify({ error: 'API route not found.' })
        };
    }

    return {
      statusCode: 405,
      headers,
      body: JSON.stringify({ error: 'Method not allowed.' })
    };
  } catch (err) {
    console.error('API Error:', err);
    return {
      statusCode: 500,
      headers,
      body: JSON.stringify({ error: 'Internal server error.' })
    };
  }
};
